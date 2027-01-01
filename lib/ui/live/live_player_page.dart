import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../crash_reporter.dart';
import '../../local_store.dart';
import '../../picture_in_picture.dart';
import '../../playback_preferences.dart';
import '../../video_output_coordinator.dart';
import '../../video_output_size.dart';
import '../../video_zoom.dart';
import '../../playback_session.dart'
    show audioOnly, videoAspectRatio, videoDisplaySize;
import '../../models.dart';
import '../app_scope.dart';
import '../player/playback_sheets.dart' show playerTheme;
import '../player/video_viewport.dart';
import '../player/window_fullscreen.dart';
import '../settings/settings_rows.dart' show SwitchTile;
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../widgets/focus_ring.dart' show KeyboardControls;
import 'adaptive/live_adaptive.dart';
import 'directory_integration/directory_access.dart';
import 'directory_integration/live_directory_host.dart';
import 'directory_integration/recording_panel.dart';
import 'insights/live_insights.dart';
import 'live_channel_switcher.dart';
import 'live_chat_overlay.dart';
import 'live_controls.dart';
import 'live_library.dart';
import 'live_messages.dart';
import 'live_panel.dart';
import 'live_panel_avoidance.dart';
import 'live_playback_watchdog.dart';
import 'live_settings.dart';
import 'player_integration/line_probe.dart';
import 'player_integration/manual_recording.dart';
import 'player_integration/network_binding.dart';
import 'player_integration/player_flow.dart';
import 'player_integration/stream_policy.dart';
import 'timeshift/live_timeshift.dart';

export 'live_messages.dart' show liveErrorMessage;

part 'player_integration/playback_actions.dart';
part 'player_integration/player_panels.dart';

class LivePlayerPage extends StatefulWidget {
  const LivePlayerPage({
    super.key,
    required this.store,
    required this.source,
    required this.sourceName,
    required this.room,
    this.profileEpoch,
    this.directMedia,
    this.statusWarning,
    this.onStarted,
    this.onChannelStarted,
    this.channels = const [],
    this.recall,
  });

  final LocalStore store;
  final int? profileEpoch;
  final String source;
  final String sourceName;
  final LiveRoom room;
  final LiveMedia? directMedia;
  final String? statusWarning;
  final VoidCallback? onStarted;
  final ValueChanged<LiveChannel>? onChannelStarted;
  final List<LiveChannel> channels;
  final LiveChannelRecall? recall;

  @override
  State<LivePlayerPage> createState() => _LivePlayerPageState();
}

String? liveRoomShareUrl(String source, LiveRoom room) {
  final share = room.shareUrl.trim();
  if (share.isNotEmpty) return share;
  final id = room.id.trim();
  if (id.isEmpty) return null;
  final template = switch (source) {
    'bilibili' || 'bililive' => 'https://live.bilibili.com/{id}',
    'huyalive' => 'https://www.huya.com/{id}',
    'douyuchat' => 'https://www.douyu.com/{id}',
    'douyinlive' => 'https://live.douyin.com/{id}',
    'kuaishoulive' => 'https://live.kuaishou.com/u/{id}',
    'picartolive' => 'https://picarto.tv/{id}',
    _ => null,
  };
  return template?.replaceAll('{id}', id);
}

enum _LiveState { loading, playing, error }

enum _LiveGesture { brightness, volume }

class _AudioOnlyStream implements Exception {
  const _AudioOnlyStream();
}

class _LivePlayerPageState extends State<LivePlayerPage>
    with WidgetsBindingObserver {
  late final AppRepository _repository;
  Player? _player;
  VideoController? _controller;
  Video? _surface;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<VideoParams>? _paramsSub;
  final _pip = PictureInPicture.instance;
  bool _miniTransition = false;
  bool _miniRequested = false;
  bool _television = false;
  LiveStreamFailure _streamFailure = LiveStreamFailure.unknown;

  bool get _videoReady =>
      _state == _LiveState.playing && _player != null && !_playingAudioOnly;
  double get _aspectRatio {
    final params = _player?.state.videoParams;
    return params == null ? 16 / 9 : videoAspectRatio(params) ?? 16 / 9;
  }

  bool get _portraitStream =>
      _player?.state.videoParams != null && _aspectRatio < 1;

  _LiveState _state = _LiveState.loading;
  String _error = '';
  String? _qualityError;
  bool _superChatAvailable = false;
  bool _showSuperChat = false;
  Timer? _superChatTimer;
  bool _pollingSuperChat = false;
  final _seenSuperChats = <String>{};
  final _superChats = <LiveSuperChat>[];
  String? _superChatError;
  late final LivePlayerFlow _flow;
  late final LiveStreamPolicy _strategy;
  late LivePlayerChannels _channels;
  late final LiveManualRecording _manual;
  LiveDirectoryService? _directory;
  bool _centerOpen = false;
  bool _serviceBusy = false;
  late final LiveInsightsSampler _insights;
  late final LiveAudioController _audio;
  final _probe = LiveLineProbe();
  LiveAdaptiveProbeReport<LiveMedia>? _measurements;
  LiveTimeshiftController? _shift;
  LivePlaybackWatchdog? _health;
  LiveLineObservation? _observation;
  Future<void> _drained = Future.value();
  bool _initializing = true;
  bool _audioBusy = false;
  bool _trackOnly = false;
  bool _manualTrack = false;
  bool _shifted = false;
  bool _replayAllowed = false;
  bool _candidateReplay = false;
  Object? _replayCheck;
  bool get _checkingReplay => _replayCheck != null;
  bool _replayDenied = false;
  bool _screenAttempted = false;
  bool _pausing = false;
  bool _deferredOpen = false;
  bool _pendingLimit = false;
  bool _revoked = false;
  BuildContext? _shareSheet;
  bool _disposed = false;
  bool _leaving = false;
  late final _profileEpoch =
      widget.profileEpoch ?? widget.recall?.epoch ?? widget.store.profileEpoch;
  int get _generation => _flow.generation;
  bool get _usable =>
      mounted && !_disposed && !_leaving && !_switchingChannel && _flow.usable;
  bool _accepts(int generation) => _usable && _flow.accepts(generation);
  bool _started = false;
  Completer<void>? _interrupted;
  List<LiveMedia> _streams = const [];
  LiveChat? _chat;
  bool _showChat = false;
  LiveMedia? _current;
  bool _playingAudioOnly = false;
  List<LiveQuality> get _qualities => _strategy.qualities;
  String get _quality => _strategy.quality;
  String _errorHint = '';
  Timer? _watchdog;
  bool get _userPaused => _flow.userPaused;
  bool _fullscreen = false;
  bool _recorded = false;
  bool _muted = false;
  double _volume = 100;
  bool _showControls = true;
  BoxFit _fit = BoxFit.contain;
  final _videoZoom = VideoZoom();
  VideoEnhancement _activeEnhancement = VideoEnhancement.off;
  bool _foreground = true;
  bool _backgrounded = false;
  bool _controlsLocked = false;
  bool? _portraitOverride;
  bool _backgroundAudio = false;
  bool get _covered =>
      _centerOpen || (_backgrounded && !_backgroundAudio && !_pip.shown);
  Timer? _sleepTimer;
  int _sleepMinutes = 0;
  Timer? _channelInputTimer;
  String _channelInput = '';
  bool _switchingChannel = false;
  final _channelsFocus = FocusNode();
  final _statusFocus = FocusNode();
  final _qualityFocus = FocusNode();
  final _lineFocus = FocusNode();
  final _moreFocus = FocusNode();
  final _unlockFocus = FocusNode();
  ({FocusNode target, int generation, FocusNode? previous})?
  _pendingStreamFocus;
  final _settingsChanges = ValueNotifier(0);
  late final _panels = LivePanelAvoidance(_pictureSize, _videoZoom);
  VoidCallback? _unwatchPanel;
  VoidCallback? _dismissPanel;
  _LiveGesture? _gesture;
  double? _gestureValue;
  double _gesturePending = 0;
  double _volumeBeforeGesture = 100;
  bool _brightnessAdjusted = false;
  String _toastMessage = '';
  Timer? _toastTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _television = AppScope.of(context).television;
    final directory = LiveDirectoryHost.maybeOf(context);
    if (!identical(directory, _directory)) {
      final lostDirectory = _directory != null && directory == null;
      _directory?.removeListener(_recordingChanged);
      _directory?.removeReplayGuard(_blocksRecording);
      _directory = directory;
      _serviceBusy = directory?.busy == true;
      directory?.addListener(_recordingChanged);
      directory?.addReplayGuard(_blocksRecording);
      if (_started) {
        if (lostDirectory) {
          _revoke();
        } else {
          _accessChanged();
        }
      }
    }
    if (_started) return;
    _started = true;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _backgrounded =
        lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.hidden;
    WidgetsBinding.instance.addObserver(this);
    _showChat = widget.store.playbackPreferences.danmaku;
    _repository = AppScope.of(context).repository;
    final store = widget.store;
    _channels = _readChannels();
    _flow = LivePlayerFlow(
      recall:
          widget.recall ??
          LiveChannelRecall.forOwner(store, _profileEpoch, [
            ..._channels.history,
            ..._channels.channels,
            ..._channels.favorites,
          ]),
      epoch: () => store.profileEpoch,
      permitted: () =>
          store.profileEpoch == _profileEpoch &&
          store.canBrowse &&
          (_directory == null ||
              identical(_directory!.access.store, store) &&
                  _directory!.current &&
                  !_directory!.multiview) &&
          _channels.allows(_entry),
    )..visible = _foreground;
    final library = store.liveLibrary;
    final saved = _roomPreference();
    _strategy = LiveStreamPolicy(
      channelKey: _roomKey,
      settings: LiveAdaptiveSettings.fromJson(
        library[LiveAdaptiveSettings.storageKey],
      ),
      saver: readLiveDataSaver(library),
      preference: library['qualityPreference'],
      savedQuality: saved['quality'] is String ? saved['quality'] : '',
      savedLine: saved['line'] is String ? saved['line'] : '',
    );
    _prepareActions();
    store.addListener(_accessChanged);
    if (!_usable) {
      _revoke();
      return;
    }
    _pip.addListener(_miniChanged);
    _pip.onAction = _miniAction;
    unawaited(_initializePlayback());
  }

  Future<void> _initializePlayback() async {
    final network = LiveNetworkBinding.shared.listen(_networkChanged);
    if (widget.directMedia == null) unawaited(_loadSuperChat());
    await Future.wait([
      network.timeout(const Duration(seconds: 2), onTimeout: () {}),
      if (widget.directMedia == null) _loadQualities(),
    ]);
    if (!_usable) return;
    _strategy.configure();
    _initializing = false;
    await _connect();
  }

  bool _loadingQualities = false;
  Future<void> _loadQualities() async {
    if (!_usable || _loadingQualities) return;
    _loadingQualities = true;
    final generation = _generation;
    try {
      final qualities = await _repository
          .liveQualities(widget.source, widget.room.id)
          .timeout(const Duration(seconds: 4));
      if (!_accepts(generation)) return;
      _setLiveState(() {
        _strategy.qualities = [
          for (final option in qualities)
            if (option.id.isNotEmpty)
              (
                id: option.id,
                rank: option.rank,
                label: _safeQualityLabel(option),
              ),
        ]..sort((a, b) => b.rank.compareTo(a.rank));
        _qualityError = null;
      });
      if (!_initializing) _applyLimit();
    } catch (error) {
      if (_accepts(generation)) {
        setState(() => _qualityError = liveErrorMessage(error, tr('无法加载清晰度')));
      }
    } finally {
      _loadingQualities = false;
    }
  }

  String _safeQualityLabel(LiveQuality option) {
    final label = sanitizeLiveLabel(option.label);
    return label.isNotEmpty ? label : tr('画质档位 {0}', [option.rank]);
  }

  String get _roomKey => '${widget.source}:${widget.room.id}';

  Map<String, dynamic> _roomPreference() {
    if (!_usable) return const {};
    final all = widget.store.liveLibrary['roomSettings'];
    if (all is! Map) return const {};
    final entry = all[_roomKey];
    return entry is Map ? Map<String, dynamic>.from(entry) : const {};
  }

  Future<void> _rememberRoom({String? quality, String? line}) async {
    if (!_usable) return;
    final room = _roomKey;
    try {
      await widget.store.updateLiveLibrary((data) {
        if (!_usable || _roomKey != room) return data;
        final all = data['roomSettings'] is Map
            ? Map<String, Object?>.from(data['roomSettings'] as Map)
            : <String, Object?>{};
        final current = all[room] is Map
            ? Map<String, Object?>.from(all[room] as Map)
            : <String, Object?>{};
        if (quality != null) {
          current['quality'] = safeQualityId(quality) ? quality : '';
        }
        if (line != null) current['line'] = line;
        all[room] = current;
        return {...data, 'roomSettings': all};
      });
    } catch (_) {
      _snack(tr('保存失败'));
    }
  }

  late final _entry = LiveChannel(
    widget.source,
    widget.sourceName,
    widget.room,
    url: widget.directMedia?.url ?? '',
    headers: widget.directMedia?.headers ?? const {},
  );

  LiveChannel _selfChannel() => _entry;

  LivePlayerChannels _readChannels() => LivePlayerChannels(
    library: widget.store.liveLibrary,
    allowsSource: _directory?.access.allowsSource ?? widget.store.allowsSource,
    playlist: widget.channels,
    current: _entry,
  );

  List<LiveChannel> _switchableChannels() => _channels.channels;

  Size? _pictureSize() {
    if (!_videoReady ||
        _fit != BoxFit.contain ||
        _pip.shown ||
        _miniTransition) {
      return null;
    }
    final aspect = videoAspectRatio(_player!.state.videoParams);
    if (aspect == null || !aspect.isFinite || aspect <= 1) return null;
    return _controller?.rect.value?.size;
  }

  void _restoreFocus(FocusNode button) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_usable || _pip.shown || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final target = _controlsLocked ? _unlockFocus : button;
      if (target.context != null && target.canRequestFocus) {
        target.requestFocus();
      } else if (_state == _LiveState.loading &&
          (target == _qualityFocus || target == _lineFocus)) {
        _pendingStreamFocus = (
          target: target,
          generation: _generation,
          previous: FocusManager.instance.primaryFocus,
        );
      }
    });
  }

  Future<T?> _openCompactPanel<T>({
    required bool channels,
    FocusNode? trigger,
    int? streamGeneration,
    required Future<T?> Function(LivePanelAnchor anchor, bool Function() active)
    show,
  }) async {
    final owner = ModalRoute.of(context);
    if (!_usable ||
        owner == null ||
        !owner.isCurrent ||
        _panels.visible.value ||
        _controlsLocked ||
        _switchingChannel ||
        _pip.shown) {
      return null;
    }
    _channelInputTimer?.cancel();
    if (_channelInput.isNotEmpty) setState(() => _channelInput = '');
    final room = _roomKey;
    final epoch = widget.store.profileEpoch;
    final button = trigger ?? (channels ? _channelsFocus : _moreFocus);
    final restore = button.hasFocus || _television || desktopPlatform;
    final anchor = _panels.open(channels: channels);
    final originalGroups = _channels.groups;
    bool active() =>
        _usable &&
        _panels.current(anchor) &&
        owner.isActive &&
        !_switchingChannel &&
        !_pip.shown &&
        (streamGeneration == null ||
            _state == _LiveState.playing && _accepts(streamGeneration)) &&
        room == _roomKey &&
        widget.store.profileEpoch == epoch;
    void invalidate() {
      if (!active() ||
          channels &&
              originalGroups.values
                  .expand((entries) => entries)
                  .any((entry) => !_channels.allows(entry))) {
        anchor.dismiss();
      }
    }

    final dependencies = Listenable.merge([
      widget.store,
      _pip,
      if (streamGeneration != null) _settingsChanges,
    ]);
    dependencies.addListener(invalidate);
    _dismissPanel = anchor.dismiss;
    _unwatchPanel = () => dependencies.removeListener(invalidate);
    try {
      final result = await show(anchor, active);
      return active() && owner.isCurrent ? result : null;
    } finally {
      _dismissPanel = null;
      _unwatchPanel?.call();
      _unwatchPanel = null;
      if (mounted && _panels.current(anchor)) {
        _panels.close(anchor);
        if (restore) _restoreFocus(button);
      }
    }
  }

  Future<void> _openChannelSwitcher() async {
    final selected = await _openCompactPanel<LiveChannel>(
      channels: true,
      show: (anchor, _) => showLiveChannelSwitcher(
        context,
        groups: _channels.groups,
        aliases: _channels.organization.aliases,
        previous: _flow.recall.previous(_roomKey),
        groupNames: {
          for (final group in _channels.organization.groups)
            'group:${group.id}': tr('收藏 · {0}', [group.name]),
        },
        playingKey: _selfChannel().key,
        anchor: anchor,
      ),
    );
    if (selected != null && mounted) _switchToChannel(selected);
  }

  void _recallChannel() {
    if (!_usable || _controlsLocked || _pip.shown) return;
    _flow.recall.retain(_channels.allows);
    final previous = _flow.recall.previous(_roomKey);
    if (previous == null) {
      _snack(tr('暂无可返回的频道'));
      return;
    }
    _switchToChannel(previous);
  }

  Future<void> _switchToChannel(LiveChannel channel) async {
    if (!_usable ||
        _controlsLocked ||
        _pip.shown ||
        _panels.visible.value ||
        ModalRoute.isCurrentOf(context) != true ||
        channel.key == _roomKey ||
        !_channels.allows(channel)) {
      return;
    }
    setState(() {
      _switchingChannel = true;
      _state = _LiveState.loading;
      _chat = null;
    });
    _channelInputTimer?.cancel();
    _sleepTimer?.cancel();
    _superChatTimer?.cancel();
    _flow.begin();
    _probe.cancel();
    unawaited(_manual.stop());
    await _releasePlayer();
    if (!mounted || _disposed || _revoked || _leaving) return;
    if (!_flow.usable ||
        !_channels.allows(channel) ||
        ModalRoute.isCurrentOf(context) != true ||
        _pip.shown) {
      _switchingChannel = false;
      if (!_flow.usable) {
        _revoke();
      } else {
        _showError(tr('频道不可用'));
      }
      return;
    }
    final next = LivePlayerPage(
      store: widget.store,
      profileEpoch: _profileEpoch,
      source: channel.source,
      sourceName: channel.sourceName,
      room: channel.room,
      directMedia: channel.url.isEmpty
          ? null
          : LiveMedia(url: channel.url, headers: channel.headers),
      channels: widget.channels,
      onChannelStarted: widget.onChannelStarted,
      recall: _flow.recall,
    );
    unawaited(
      Navigator.of(context).pushReplacement<void, void>(
        MaterialPageRoute<void>(builder: (_) => next),
      ),
    );
  }

  void _switchRelative(int delta) {
    final list = _switchableChannels();
    if (list.length <= 1) return;
    final key = _selfChannel().key;
    final index = list.indexWhere((channel) => channel.key == key);
    final next = ((index < 0 ? 0 : index) + delta) % list.length;
    _switchToChannel(list[next < 0 ? next + list.length : next]);
  }

  void _nextFavorite() {
    final favorites = _channels.favorites;
    if (favorites.isEmpty) {
      _snack(tr('还没有收藏的直播频道'));
      return;
    }
    final key = _selfChannel().key;
    final index = favorites.indexWhere((channel) => channel.key == key);
    _switchToChannel(favorites[(index + 1) % favorites.length]);
  }

  Future<void> _toggleFavorite() async {
    if (!_usable || _controlsLocked || _pip.shown || _panels.visible.value) {
      return;
    }
    final access = _directory?.access ?? LiveDirectoryAccess(widget.store);
    try {
      final favorite = await access.toggleFavorite(_channels.original(_entry));
      _snack(favorite ? tr('已收藏频道') : tr('已取消收藏'));
    } catch (_) {
      _snack(tr('无法保存直播资料，请重试'));
    }
  }

  void _snack(String message) {
    if (!_usable) return;
    _toastTimer?.cancel();
    setState(() => _toastMessage = message);
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _toastMessage == message) {
        setState(() => _toastMessage = '');
      }
    });
  }

  void _refreshSettings() {
    if (!_panels.visible.value || !_usable) return;
    _settingsChanges.value++;
    _panels.schedule();
  }

  void _setLiveState(VoidCallback change) {
    setState(change);
    _refreshSettings();
  }

  Future<void> _loadSuperChat() async {
    if (!_usable || _pollingSuperChat) return;
    _pollingSuperChat = true;
    try {
      final items = await _repository.liveSuperChats(
        widget.source,
        widget.room.id,
      );
      if (!_usable) return;
      _setLiveState(() {
        _superChatAvailable = items != null;
        _superChatError = null;
        for (final item in items ?? const <LiveSuperChat>[]) {
          if (_seenSuperChats.add(item.id)) _superChats.add(item);
        }
        while (_seenSuperChats.length > 200) {
          _seenSuperChats.remove(_seenSuperChats.first);
        }
        if (_superChats.length > 3) {
          _superChats.removeRange(0, _superChats.length - 3);
        }
      });
    } catch (error) {
      if (_usable) {
        _setLiveState(
          () => _superChatError = liveErrorMessage(error, tr('超级留言加载失败')),
        );
      }
    } finally {
      _pollingSuperChat = false;
    }
  }

  void _setSuperChat(bool enabled) {
    _setLiveState(() => _showSuperChat = enabled);
    _superChatTimer?.cancel();
    if (_showSuperChat) {
      unawaited(_loadSuperChat());
      _superChatTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
          unawaited(_loadSuperChat());
        }
      });
    }
  }

  Future<void> _shareRoom() async {
    if (!_usable) return;
    final url = liveRoomShareUrl(widget.source, widget.room);
    if (url == null || !mounted) {
      if (mounted) _snack(tr('此直播间没有可复制的网页链接'));
      return;
    }
    await showLivePanel<void>(
      context,
      title: widget.room.name,
      builder: (sheet) {
        _shareSheet = sheet;
        if (!_usable) {
          _dismissShare();
          return const SizedBox.shrink();
        }
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
          children: [
            SelectableText(
              url,
              style: Theme.of(
                sheet,
              ).textTheme.bodyMedium?.copyWith(color: Colors.white70),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () async {
                if (!_usable || ModalRoute.isCurrentOf(sheet) != true) return;
                await Clipboard.setData(ClipboardData(text: url));
                if (!_usable ||
                    _switchingChannel ||
                    !sheet.mounted ||
                    ModalRoute.isCurrentOf(sheet) != true) {
                  return;
                }
                Navigator.pop(sheet);
                _snack(tr('直播间链接已复制'));
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: Text(tr('复制链接')),
            ),
          ],
        );
      },
    );
    _shareSheet = null;
  }

  void _dismissShare() {
    final sheet = _shareSheet;
    if (sheet == null) return;
    _shareSheet = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (sheet.mounted && ModalRoute.isCurrentOf(sheet) == true) {
        Navigator.pop(sheet);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    _dismissShare();
    _directory?.removeListener(_recordingChanged);
    _directory?.removeReplayGuard(_blocksRecording);
    widget.store.removeListener(_accessChanged);
    _flow.close();
    _probe.cancel();
    _manual.close();
    unawaited(LiveNetworkBinding.shared.remove(_networkChanged));
    WidgetsBinding.instance.removeObserver(this);
    _channelsFocus.dispose();
    _statusFocus.dispose();
    _qualityFocus.dispose();
    _lineFocus.dispose();
    _moreFocus.dispose();
    _unlockFocus.dispose();
    _unwatchPanel?.call();
    _unwatchPanel = null;
    _dismissPanel = null;
    _panels.dispose();
    _videoZoom.dispose();
    _settingsChanges.dispose();
    _sleepTimer?.cancel();
    _channelInputTimer?.cancel();
    _toastTimer?.cancel();
    if (_brightnessAdjusted) unawaited(AppDevice.resetBrightness());
    _superChatTimer?.cancel();
    _pip.removeListener(_miniChanged);
    if (_pip.onAction == _miniAction) {
      _pip.onAction = null;
      _pip.clear();
    }
    if (_miniRequested && _pip.window && !_miniTransition) {
      unawaited(_restoreMini());
    }
    unawaited(_releasePlayer());
    _audio.dispose();
    _insights.removeListener(_sampledNetwork);
    _insights.dispose();
    if (_fullscreen || _portraitOverride != null) {
      unawaited(_applyFullscreen(false));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_usable) return;
    final foreground = state == AppLifecycleState.resumed;
    if (mounted && _foreground != foreground) {
      final player = _player;
      if (!foreground && player != null) {
        VideoOutputCoordinator.suspendLive(player);
      }
      setState(() => _foreground = foreground);
    }
    _flow.visible = !_centerOpen && (foreground || _pip.active);
    _health?.reset();
    if (!foreground) {
      _replayCheck = null;
      _shift?.cancelAuthorization();
      _cancelProbe();
      _channelInputTimer?.cancel();
      _channelInput = '';
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _backgrounded = true;
      unawaited(_syncBackground());
    } else if (foreground) {
      _backgrounded = false;
      unawaited(LiveNetworkBinding.shared.refresh());
      unawaited(_syncBackground());
    }
  }

  @override
  void didHaveMemoryPressure() {
    unawaited(_shift?.memoryPressure());
  }

  Future<void> _releasePlayer({bool failed = false}) {
    _watchdog?.cancel();
    _watchdog = null;
    _health = null;
    _shifted = false;
    _replayAllowed = false;
    _candidateReplay = false;
    _replayCheck = null;
    _replayDenied = false;
    _probe.cancel();
    if (!_disposed && _insights.running) _insights.stop();
    _finishObservation(failed);
    final shift = _shift;
    _shift = null;
    final closed = shift?.close();
    shift?.dispose();
    final interrupted = _interrupted;
    if (interrupted != null && !interrupted.isCompleted) interrupted.complete();
    _interrupted = null;
    final subscription = _errorSub;
    final completed = _completedSub;
    _completedSub = null;
    final player = _player;
    final playing = _playingSub;
    if (player != null) VideoOutputCoordinator.disposeLive(player);
    _activeEnhancement = VideoEnhancement.off;
    final params = _paramsSub;
    _playingSub = null;
    _paramsSub = null;
    _errorSub = null;
    _player = null;
    _controller?.rect.removeListener(_panels.schedule);
    _controller = null;
    _surface = null;
    _syncMini();
    if (player == null) return _drained;
    return _drained = _drained.then((_) async {
      try {
        await Future.wait<void>([
          ?closed,
          if (subscription != null) subscription.cancel(),
          if (completed != null) completed.cancel(),
          if (playing != null) playing.cancel(),
          if (params != null) params.cancel(),
        ]);
      } catch (_) {
      } finally {
        await player.dispose().catchError((Object _) {});
      }
    });
  }

  Player _createPlayer() {
    final player = Player(
      configuration: PlayerConfiguration(
        bufferSize: _strategy.policy.buffer.demuxerMaxBytes,
        logLevel: Platform.isWindows ? MPVLogLevel.warn : MPVLogLevel.error,
      ),
    );
    _player = player;
    _controller = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
    );
    _controller!.rect.addListener(_panels.schedule);
    _playingSub = player.stream.playing.listen((_) {
      if (_usable && identical(player, _player)) _syncMini();
    });
    _paramsSub = player.stream.videoParams.listen((_) {
      if (!_usable || player != _player) return;
      _panels.schedule();
      _syncMini();
      if (_fullscreen) unawaited(_applyFullscreen(true));
    });
    return player;
  }

  Future<void> _configureLive(Player player) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    if (Platform.isWindows) await platform.setProperty('scale', 'spline36');
    await platform.setProperty('network-timeout', '20');
    final buffer = _strategy.policy.buffer;
    for (final property in buffer.playerProperties.entries) {
      await platform.setProperty(property.key, property.value);
    }
    await platform.setProperty('cache-pause-initial', 'yes');
    await platform.setProperty(
      'cache-pause-wait',
      '${buffer.startupBuffer.inMilliseconds / 1000}',
    );
    if (Platform.isAndroid) {
      await platform.setProperty('hwdec', 'auto-safe');
      await platform.setProperty('vd-lavc-skiploopfilter', 'nonkey');
      await platform.setProperty('vd-lavc-fast', 'yes');
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('framedrop', 'vo');
    }
  }

  Future<void> _connect({bool recover = false, bool manual = false}) async {
    if (!_usable || _initializing || _userPaused) return;
    if (_covered) {
      _deferredOpen = true;
      return;
    }
    _deferredOpen = false;
    final generation = _flow.begin(manual: manual);
    _streamFailure = LiveStreamFailure.unknown;
    final release = _releasePlayer();
    _setLiveState(() {
      _state = _LiveState.loading;
      _measurements = null;
      _error = '';
    });
    try {
      await release;
      if (!_accepts(generation)) return;
      if (_covered) {
        _deferredOpen = true;
        return;
      }
      if (_pendingLimit && !_audioBusy) {
        _strategy.configure();
        _pendingLimit = false;
      }
      final media =
          widget.directMedia ??
          await _repository.livePlayback(
            widget.source,
            widget.room.id,
            quality: _quality,
            recover: recover,
          );
      if (!_accepts(generation)) return;
      if (_covered) {
        _deferredOpen = true;
        return;
      }
      _chat = media.chat;
      _streams = _strategy.resolve(media);
      if (_streams.isEmpty && _chat != null) {
        _setLiveState(() {
          _current = null;
          _playingAudioOnly = false;
          _showChat = true;
          _state = _LiveState.playing;
        });
        return;
      }
      final order = _strategy.order(
        previous: recover ? _current : null,
        audio: _audio.manualAudio || _audio.automaticAudio || _manualTrack,
      );
      if (order.isEmpty && _streams.isNotEmpty) {
        _showError(tr('没有可确认符合画质上限的线路'));
        return;
      }
      final opened = await _tryStreams(order, generation);
      if (opened || !_accepts(generation)) return;
      final failureKind = _streamFailure == LiveStreamFailure.unknown
          ? LiveStreamFailure.line
          : _streamFailure;
      if (_streams.isNotEmpty && _scheduleRecovery(generation, failureKind)) {
        return;
      }
      _showError(_lineError(_streams), kind: failureKind);
    } catch (error) {
      if (!_accepts(generation)) return;
      final reason = liveErrorMessage(error, tr('无法获取直播地址'));
      final kind = classifyLiveFailure(
        error is AppFailure ? error.message : reason,
      );
      if (kind == LiveStreamFailure.network &&
          _scheduleRecovery(generation, kind)) {
        return;
      }
      _showError(reason, kind: kind);
    }
  }

  String _lineError(List<LiveMedia> streams) => streams.isEmpty
      ? tr('直播源未返回可用线路')
      : tr('播放器无法打开这 {0} 条直播线路', [streams.length]);

  void _showError(
    String reason, {
    LiveStreamFailure kind = LiveStreamFailure.unknown,
  }) {
    if (!_usable) return;
    _flow.begin();
    unawaited(_releasePlayer(failed: true));
    if (kind.terminal) unawaited(_manual.stop());
    _setLiveState(() {
      _state = _LiveState.error;
      _error = reason;
      _errorHint = switch (kind) {
        LiveStreamFailure.network => tr('网络连接异常，请检查网络后重新连接'),
        LiveStreamFailure.ended => tr('直播可能已结束或主播已下播'),
        LiveStreamFailure.line => tr('当前线路无法播放，可尝试切换线路或重新连接'),
        LiveStreamFailure.drm => tr('该直播受版权保护或当前设备无法解码，暂不支持播放'),
        LiveStreamFailure.unknown => '',
      };
    });
    _syncMini();
  }

  Future<bool> _tryStreams(List<LiveMedia> streams, int generation) async {
    final discoveredAudio = <LiveMedia>[];
    for (final stream in streams) {
      if (!_accepts(generation) || _streamFailure.terminal) return false;
      try {
        if (await _open(
          stream,
          generation,
          acceptAudio:
              stream.likelyAudioOnly || identical(stream, streams.last),
        )) {
          return true;
        }
      } on _AudioOnlyStream {
        discoveredAudio.add(stream);
      } catch (_) {
        // Keep credential-bearing playback URLs out of error messages.
      }
    }
    for (final stream in discoveredAudio) {
      if (!_accepts(generation) || _streamFailure.terminal) return false;
      try {
        if (await _open(stream, generation, acceptAudio: true)) return true;
      } catch (_) {}
    }
    return false;
  }

  Future<bool> _switchStream(LiveMedia stream) async {
    if (!_usable ||
        _state != _LiveState.playing ||
        _userPaused ||
        !_streams.contains(stream)) {
      return false;
    }
    if (identical(stream, _current)) return true;
    final generation = _flow.begin(manual: true);
    _streamFailure = LiveStreamFailure.unknown;
    _setLiveState(() => _state = _LiveState.loading);
    final choices = [stream, ?_current];
    final opened = await _tryStreams(choices, generation);
    if (!_accepts(generation)) return false;
    if (!opened) {
      _showError(_lineError(choices), kind: _streamFailure);
      return false;
    }
    return identical(_current, stream);
  }

  Future<void> _applyFullscreen(bool enabled) async {
    if (desktopPlatform) {
      await setWindowFullScreen(enabled);
      return;
    }
    if (enabled) {
      await AppDevice.setPlayerOrientation(
        (_portraitOverride ?? _portraitStream)
            ? PlayerOrientation.lockedPortrait
            : PlayerOrientation.lockedLandscape,
      );
    } else {
      _portraitOverride = null;
      await AppDevice.releaseOrientation();
    }
    try {
      await SystemChrome.setEnabledSystemUIMode(
        enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } catch (_) {}
  }

  void _toggleFullscreen() {
    if (AppScope.of(context).television) return;
    setState(() {
      _fullscreen = !_fullscreen;
      _showControls = true;
    });
    unawaited(_applyFullscreen(_fullscreen));
  }

  Future<bool> _open(
    LiveMedia media,
    int generation, {
    required bool acceptAudio,
  }) async {
    if (!_accepts(generation)) return false;
    await _releasePlayer();
    if (!_accepts(generation)) return false;
    if (_covered) {
      _deferredOpen = true;
      _flow.begin();
      return false;
    }
    final player = _createPlayer();
    bool owns() => _accepts(generation) && identical(player, _player);
    final observation = _observation = LiveLineObservation(
      _strategy.keyOf(media)!,
    );
    if (Platform.isWindows && player.platform is NativePlayer) {
      CrashReporter.noteWindowsPlayback(backend: 'mpv');
    }
    final controller = _controller!;
    final interrupted = _interrupted = Completer<void>();
    var failed = false;
    var opening = true;
    void failedStream(LiveStreamFailure kind) {
      if (!owns() || failed) return;
      failed = true;
      if (!interrupted.isCompleted) interrupted.complete();
      _streamFailure = kind;
      if (_state == _LiveState.playing) {
        if (!kind.terminal && _shift?.disconnected() == true) {
          _watchdog?.cancel();
          _finishObservation(true);
          _setLiveState(() => _showControls = true);
          return;
        }
        if (_scheduleRecovery(generation, kind)) return;
        _showError(
          kind == LiveStreamFailure.ended ? tr('直播已结束') : tr('直播已断开'),
          kind: kind,
        );
      }
    }

    _errorSub = player.stream.error.listen((message) {
      if (message.trim().isNotEmpty) {
        failedStream(classifyLiveFailure(message));
      }
    });
    _completedSub = player.stream.completed.listen((ended) {
      if (ended) failedStream(LiveStreamFailure.ended);
    });
    _setLiveState(() {});
    try {
      final audio = await Future.any<bool>([
        () async {
          await _configureLive(player).catchError((Object _) {});
          if (!opening || !owns() || failed) return false;
          await _prepareTimeshift(player, media, generation);
          if (!opening || !owns() || failed) return false;
          await player.setVolume(_muted ? 0 : _volume);
          if (!opening || !owns() || failed) return false;
          await player.open(
            Media(
              media.url,
              httpHeaders: media.url.startsWith('http') ? media.headers : null,
            ),
          );
          if (!opening || !owns() || failed) return false;
          observation.opened();
          return Future.any<bool>([
            controller.waitUntilFirstFrameRendered.then((_) => false),
            () async {
              final progress = LiveAudioProgress(
                media.audioOnly
                    ? const Duration(milliseconds: 300)
                    : const Duration(seconds: 2),
              );
              while (opening && owns() && !interrupted.isCompleted) {
                final state = player.state;
                if (progress.ready(
                  state.position,
                  playingAudio: state.playing && audioOnly(state.tracks),
                )) {
                  if (!acceptAudio) throw const _AudioOnlyStream();
                  return true;
                }
                await Future<void>.delayed(const Duration(milliseconds: 150));
              }
              return false;
            }(),
          ]);
        }(),
        interrupted.future.then((_) => false),
      ]).timeout(_strategy.policy.buffer.startupTimeout);
      opening = false;
      if (!owns() || failed) return false;
      observation.ready();
      _strategy.playing(media);
      _setLiveState(() {
        _current = media;
        _playingAudioOnly = audio;
        _trackOnly = false;
        _state = _LiveState.playing;
        _showControls = true;
      });
      final pending = _pendingStreamFocus;
      _pendingStreamFocus = null;
      if (pending != null &&
          pending.generation == generation &&
          pending.previous == FocusManager.instance.primaryFocus) {
        _restoreFocus(pending.target);
      }
      _shift?.start();
      _insights.updateNetwork(_strategy.network);
      _insights.start(sessionKey: _roomKey);
      _startWatchdog(
        player,
        generation,
        () => failedStream(LiveStreamFailure.network),
      );
      if (Platform.isWindows) {
        unawaited(_recordWindowsPlayback(player, generation));
      }
      _syncMini();
      if (!_recorded && _flow.started(generation, _channels.original(_entry))) {
        _recorded = true;
        try {
          if (widget.onChannelStarted case final callback?) {
            callback(_channels.original(_entry));
          } else {
            widget.onStarted?.call();
          }
        } catch (_) {
          _snack(tr('无法保存直播资料，请重试'));
        }
      }
      if (!audio &&
          !_audioBusy &&
          (_manualTrack ||
              _audio.manualAudio ||
              _audio.automaticAudio && _strategy.network.screenOff == true)) {
        _audioBusy = true;
        try {
          await _setTrackOnly(true);
        } finally {
          _audioBusy = false;
        }
        if (!owns()) return false;
        _refreshSettings();
      }
      unawaited(_syncBackground());
      return true;
    } finally {
      opening = false;
      if (owns() && _state != _LiveState.playing) {
        final release = _releasePlayer(failed: true);
        _setLiveState(() {});
        await release;
      }
    }
  }

  Future<void> _recordWindowsPlayback(Player player, int generation) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    try {
      final requested = await platform.getProperty('hwdec');
      final active = await platform.getProperty('hwdec-current');
      if (!mounted ||
          generation != _generation ||
          !identical(player, _player)) {
        return;
      }
      CrashReporter.noteWindowsPlayback(
        backend: 'mpv',
        requestedDecoder: requested,
        activeDecoder: active,
      );
    } catch (_) {
      return;
    }
  }

  void _syncMini() {
    if (_pip.onAction != _miniAction) return;
    final player = _player;
    final playing = player?.state.playing ?? false;
    _pip.update(
      aspectRatio: _aspectRatio,
      playing: playing,
      hasPrevious: false,
      hasNext: false,
      autoEnter:
          _videoReady &&
          !_centerOpen &&
          playing &&
          !_television &&
          widget.store.playbackPreferences.autoPictureInPicture,
      iosPlayer: _videoReady && Platform.isIOS ? player : null,
    );
    if (_videoReady && !_miniTransition) _pip.resize(_aspectRatio);
  }

  void _miniChanged() {
    if (!_usable || _pip.onAction != _miniAction) return;
    _flow.visible = !_centerOpen && (_foreground || _pip.active);
    _health?.reset();
    if (_pip.shown) {
      _replayCheck = null;
      _shift?.cancelAuthorization();
      _cancelProbe();
    }
    unawaited(_syncBackground());
    _syncMini();
    _setLiveState(() {});
  }

  void _miniAction(String action) {
    final player = _player;
    if (!_usable || player == null) return;
    if (action == 'toggle' ||
        action == 'play' && !player.state.playing ||
        action == 'pause' && player.state.playing) {
      unawaited(_togglePlay());
    }
  }

  Future<void> _enterMini() async {
    if (!_usable ||
        _audioBusy ||
        _miniTransition ||
        !_videoReady ||
        !_pip.available ||
        _pip.shown) {
      return;
    }
    _miniTransition = true;
    try {
      if (_fullscreen || _portraitOverride != null) {
        setState(() => _fullscreen = false);
        await _applyFullscreen(false);
      }
      if (!_usable || !_videoReady) return;
      _miniRequested = true;
      _syncMini();
      await _pip.enter(_aspectRatio, frame: widget.store.miniWindow);
    } finally {
      _miniTransition = false;
      if (!mounted && _miniRequested && _pip.window) {
        unawaited(_restoreMini());
      }
    }
  }

  Future<void> _restoreMini() async {
    if (_miniTransition) return;
    _miniTransition = true;
    try {
      final frame = await _pip.exit();
      if (frame != null && _usable) {
        await widget.store.setMiniWindow(frame).catchError((Object _) {});
      }
    } finally {
      _miniTransition = false;
      _miniRequested = false;
    }
  }

  Future<void> _closeMini() async {
    if (_miniTransition) return;
    await _restoreMini();
    if (mounted) await Navigator.of(context).maybePop();
  }

  Widget _miniControls() => Stack(
    fit: StackFit.expand,
    children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) =>
            unawaited(windowManager.startDragging().catchError((Object _) {})),
        onDoubleTap: () => unawaited(_restoreMini()),
      ),
      Positioned(
        top: 2,
        right: 2,
        child: Row(
          children: [
            _miniButton(Icons.open_in_full_rounded, tr('还原播放器'), _restoreMini),
            _miniButton(Icons.close_rounded, tr('关闭直播'), _closeMini),
          ],
        ),
      ),
      if (_videoReady)
        Align(
          alignment: Alignment.bottomCenter,
          child: StreamBuilder<bool>(
            stream: _player?.stream.playing,
            initialData: _player?.state.playing,
            builder: (context, snapshot) => _miniButton(
              snapshot.data == true
                  ? Icons.pause_rounded
                  : Icons.play_arrow_rounded,
              snapshot.data == true ? tr('暂停') : tr('播放'),
              _togglePlay,
            ),
          ),
        )
      else if (_state == _LiveState.error)
        Center(
          child: _miniButton(
            Icons.refresh_rounded,
            tr('重新连接'),
            () async => _reconnect(),
          ),
        ),
    ],
  );

  Widget _miniButton(
    IconData icon,
    String tooltip,
    Future<void> Function() action,
  ) => IconButton.filledTonal(
    style: IconButton.styleFrom(
      backgroundColor: Colors.black54,
      foregroundColor: Colors.white,
    ),
    icon: Icon(icon, size: 19),
    tooltip: tooltip,
    onPressed: () => unawaited(action()),
  );

  void _startWatchdog(Player player, int generation, VoidCallback onStall) {
    _watchdog?.cancel();
    final clock = Stopwatch()..start();
    final watchdog = _health = LivePlaybackWatchdog(
      bufferingLimit: _strategy.policy.buffer.rebufferTimeout,
    );
    _watchdog = Timer.periodic(const Duration(seconds: 2), (timer) {
      if (!_accepts(generation) ||
          !identical(player, _player) ||
          _state != _LiveState.playing) {
        timer.cancel();
        return;
      }
      final active =
          _flow.canMonitor && !_pausing && !(_shift?.suspendWatchdog ?? false);
      _observation?.sample(active: active, buffering: player.state.buffering);
      final health = watchdog.sample(
        clock.elapsed,
        player.state.position,
        active: active,
        buffering: player.state.buffering,
      );
      if (health == LivePlaybackHealth.stable) _flow.recoveries = 0;
      final change = _strategy.observe(
        health,
        watchdog.lastStallReason,
        allowChange:
            active &&
            !_playingAudioOnly &&
            !_audioBusy &&
            !_manual.busy &&
            !_pip.shown &&
            !_replaying &&
            !_panels.visible.value,
      );
      if (change == LiveAdaptiveQualityAction.upgrade) {
        _snack(tr('播放稳定，恢复画质'));
        unawaited(_connect());
        return;
      }
      if (health == LivePlaybackHealth.stalled) {
        timer.cancel();
        if (change == LiveAdaptiveQualityAction.downgrade) {
          _snack(tr('已自动降低画质'));
        }
        onStall();
      }
    });
  }

  Future<void> _togglePlay() =>
      _setPaused(!_userPaused && _player?.state.playing == true);

  void _toggleControls() {
    if (!_videoReady || _television) return;
    setState(() => _showControls = !_showControls);
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    if (!_muted && _volume <= 1) _volume = 100;
    final volume = _player?.setVolume(_muted ? 0 : _volume);
    unawaited(volume?.catchError((Object _) {}));
  }

  void _toggleChat() => setState(() => _showChat = !_showChat);

  void _toggleControlsLock() {
    setState(() {
      _controlsLocked = !_controlsLocked;
      _showControls = !_controlsLocked;
    });
    if (!_controlsLocked &&
        (_television || desktopPlatform || _unlockFocus.hasFocus)) {
      _restoreFocus(_moreFocus);
    }
  }

  void _toggleOrientationOverride() {
    final next = MediaQuery.orientationOf(context) == Orientation.landscape;
    setState(() => _portraitOverride = next);
    unawaited(
      AppDevice.setPlayerOrientation(
        next
            ? PlayerOrientation.lockedPortrait
            : PlayerOrientation.lockedLandscape,
      ),
    );
    _snack(next ? tr('竖屏显示') : tr('横屏显示'));
  }

  void _setSleepTimer(int picked) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _setLiveState(() => _sleepMinutes = picked);
    if (picked == 0) {
      _snack(tr('已取消定时关闭'));
      return;
    }
    _sleepTimer = Timer(Duration(minutes: picked), () {
      if (!_usable) return;
      _setLiveState(() {
        _sleepMinutes = 0;
        _showControls = true;
      });
      unawaited(_setPaused(true, sleep: true));
    });
    _snack(tr('{0} 分钟后暂停播放', [picked]));
  }

  Future<void> _gestureStart(DragStartDetails details) async {
    if (_controlsLocked) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.width <= 0) return;
    final kind = details.localPosition.dx < box.size.width / 2
        ? _LiveGesture.brightness
        : _LiveGesture.volume;
    setState(() {
      _gesture = kind;
      _gestureValue = null;
      _gesturePending = 0;
    });
    if (kind == _LiveGesture.brightness) {
      final value = await AppDevice.brightness();
      if (!mounted || _gesture != kind || _gestureValue != null) return;
      if (value == null) {
        setState(() => _gesture = null);
        return;
      }
      _applyGesture(value + _gesturePending);
    } else {
      _volumeBeforeGesture = _muted ? 0 : _volume / 100;
      _applyGesture(_volumeBeforeGesture + _gesturePending);
    }
  }

  void _gestureUpdate(DragUpdateDetails details) {
    final kind = _gesture;
    if (kind == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.height <= 0) return;
    final delta = -details.delta.dy / box.size.height;
    if (_gestureValue case final value?) {
      _applyGesture(value + delta);
    } else {
      _gesturePending += delta;
    }
  }

  void _applyGesture(double value) {
    final next = value.clamp(0.0, 1.0);
    setState(() => _gestureValue = next);
    if (_gesture == _LiveGesture.brightness) {
      _brightnessAdjusted = true;
      unawaited(AppDevice.setBrightness(next));
    } else {
      _volume = next * 100;
      _muted = next <= 0.001;
      final player = _player;
      if (player != null) {
        unawaited(player.setVolume(_volume).catchError((Object _) {}));
      }
    }
  }

  void _gestureEnd(DragEndDetails _) {
    if (_gesture == null) return;
    setState(() {
      _gesture = null;
      _gestureValue = null;
    });
  }

  void _appendChannelDigit(int digit) {
    if (_pip.shown ||
        _controlsLocked ||
        _panels.visible.value ||
        _switchingChannel) {
      return;
    }
    final current = _channelInput == '0' ? '' : _channelInput;
    final next = '$current$digit';
    if (next.length > 4) return;
    setState(() => _channelInput = next);
    _channelInputTimer?.cancel();
    _channelInputTimer = Timer(
      const Duration(milliseconds: 900),
      _commitChannelInput,
    );
  }

  void _commitChannelInput() {
    final value = int.tryParse(_channelInput);
    if (!mounted) return;
    setState(() => _channelInput = '');
    if (value == null ||
        _controlsLocked ||
        _panels.visible.value ||
        _pip.shown) {
      return;
    }
    final list = _switchableChannels();
    if (value < 1 || value > list.length) {
      _snack(tr('没有第 {0} 个频道', [value]));
      return;
    }
    _switchToChannel(list[value - 1]);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        !_usable ||
        _pip.shown ||
        _controlsLocked ||
        _panels.visible.value ||
        ModalRoute.isCurrentOf(context) != true ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final VoidCallback? action = switch (event.logicalKey) {
      LogicalKeyboardKey.keyB || LogicalKeyboardKey.mediaLast => _recallChannel,
      LogicalKeyboardKey.channelUp => () => _switchRelative(1),
      LogicalKeyboardKey.channelDown => () => _switchRelative(-1),
      LogicalKeyboardKey.keyI || LogicalKeyboardKey.info => _openInsights,
      LogicalKeyboardKey.keyL => _openStrategy,
      LogicalKeyboardKey.keyT => () => _openTools(_PlayerSection.replay),
      LogicalKeyboardKey.keyR || LogicalKeyboardKey.mediaRecord =>
        () => _openTools(_PlayerSection.recording),
      LogicalKeyboardKey.mediaRewind => () => _rewind(TimeshiftStep.ten),
      LogicalKeyboardKey.keyJ => () => _rewind(TimeshiftStep.thirty),
      LogicalKeyboardKey.keyG || LogicalKeyboardKey.mediaFastForward => _goLive,
      _ => null,
    };
    if (action != null) {
      action();
      return KeyEventResult.handled;
    }
    final digit = _digitKeys[event.logicalKey];
    if (digit == null) return KeyEventResult.ignored;
    _appendChannelDigit(digit);
    return KeyEventResult.handled;
  }

  static final Map<LogicalKeyboardKey, int> _digitKeys = {
    LogicalKeyboardKey.digit0: 0,
    LogicalKeyboardKey.digit1: 1,
    LogicalKeyboardKey.digit2: 2,
    LogicalKeyboardKey.digit3: 3,
    LogicalKeyboardKey.digit4: 4,
    LogicalKeyboardKey.digit5: 5,
    LogicalKeyboardKey.digit6: 6,
    LogicalKeyboardKey.digit7: 7,
    LogicalKeyboardKey.digit8: 8,
    LogicalKeyboardKey.digit9: 9,
    LogicalKeyboardKey.numpad0: 0,
    LogicalKeyboardKey.numpad1: 1,
    LogicalKeyboardKey.numpad2: 2,
    LogicalKeyboardKey.numpad3: 3,
    LogicalKeyboardKey.numpad4: 4,
    LogicalKeyboardKey.numpad5: 5,
    LogicalKeyboardKey.numpad6: 6,
    LogicalKeyboardKey.numpad7: 7,
    LogicalKeyboardKey.numpad8: 8,
    LogicalKeyboardKey.numpad9: 9,
  };

  String get _statusLabel => switch (_state) {
    _LiveState.loading when _flow.recoveries > 0 => tr('重连中 {0}/{1}', [
      _flow.recoveries,
      LivePlayerFlow.maxRecoveries,
    ]),
    _LiveState.loading => tr('连接中'),
    _LiveState.error => tr('连接失败'),
    _LiveState.playing when _player == null => tr('仅弹幕'),
    _LiveState.playing when _player!.state.buffering => tr('缓冲中'),
    _LiveState.playing when !_player!.state.playing => tr('已暂停'),
    _LiveState.playing when _playingAudioOnly => tr('纯音频'),
    _LiveState.playing => tr('直播中'),
  };

  String? get _qualityLabel {
    if (_playingAudioOnly) return tr('纯音频');
    if (_current case final current?) {
      final label = sanitizeLiveLabel(current.qualityLabel);
      if (label.isNotEmpty) return label;
      if (current.quality > 0) return '${current.quality}p';
    }
    for (final quality in _qualities) {
      if (quality.id == _quality) return quality.label;
    }
    return _qualities.isEmpty ? null : tr('自动画质');
  }

  int? get _lineIndex {
    final index = _streams.indexWhere((stream) => identical(stream, _current));
    return index < 0 ? null : index + 1;
  }

  String _streamTitle(LiveMedia stream, int index) {
    final line = tr('线路 {0}', [index + 1]);
    final label = sanitizeLiveLabel(stream.qualityLabel);
    if (label.isNotEmpty) return '$line · $label';
    if (stream.quality > 0) return '$line · ${stream.quality}p';
    return line;
  }

  bool get _topVisible => _showControls || !_videoReady;

  bool _scheduleRecovery(int generation, LiveStreamFailure kind) {
    if (!_flow.retry(generation, kind, () {
      if (_accepts(generation)) unawaited(_connect(recover: _current != null));
    })) {
      return false;
    }
    unawaited(_releasePlayer(failed: true));
    _setLiveState(() {
      _state = _LiveState.loading;
      _error = '';
    });
    return true;
  }

  void _reconnect() {
    if (!_usable || _state == _LiveState.loading || _audioBusy) return;
    _flow.userPaused = false;
    unawaited(_connect(recover: _current != null, manual: true));
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: AppTheme.systemBars(Brightness.dark),
    child: Theme(
      data: playerTheme(context),
      child: KeyboardControls(child: _playerView()),
    ),
  );

  Widget _playerView() {
    if (_revoked) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(tr('权限或频道不可用，已停止播放'))),
      );
    }
    final controller = _controller;
    final mini = _pip.shown && _pip.onAction == _miniAction;
    final desktopMini = mini && _pip.window;
    final hasPlayback = _player != null && _state == _LiveState.playing;
    final canLift = !mini && _videoReady && _fit == BoxFit.contain;
    _panels.schedule();
    return PopScope(
      canPop: !_fullscreen && !desktopMini,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _leaving = true;
          _flow.begin();
          return;
        }
        if (desktopMini) {
          unawaited(_restoreMini());
        } else if (_fullscreen) {
          _toggleFullscreen();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.f11,
            includeRepeats: false,
          ): () {
            if (!mini && !_controlsLocked && !_panels.visible.value) {
              _toggleFullscreen();
            }
          },
          const SingleActivator(
            LogicalKeyboardKey.space,
            includeRepeats: false,
          ): () {
            if (!_controlsLocked && !_panels.visible.value) {
              unawaited(_togglePlay());
            }
          },
        },
        child: Focus(
          autofocus: true,
          onKeyEvent: _handleKey,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              key: _panels.viewport,
              fit: StackFit.expand,
              children: [
                if (controller != null)
                  GestureDetector(
                    key: ObjectKey(controller),
                    behavior: HitTestBehavior.opaque,
                    onTap: mini || _controlsLocked ? null : _toggleControls,
                    onDoubleTap: mini || _controlsLocked
                        ? null
                        : _toggleFullscreen,
                    onVerticalDragStart:
                        mini || _controlsLocked || _state != _LiveState.playing
                        ? null
                        : (details) => unawaited(_gestureStart(details)),
                    onVerticalDragUpdate: mini || _controlsLocked
                        ? null
                        : _gestureUpdate,
                    onVerticalDragEnd: mini || _controlsLocked
                        ? null
                        : _gestureEnd,
                    child: LivePanelTranslation(
                      lift: _panels.lift,
                      enabled: canLift,
                      child: _video(controller, mini),
                    ),
                  ),
                if (_chat case final LiveChat chat
                    when !mini && _showChat && _state == _LiveState.playing)
                  StreamBuilder<VideoParams>(
                    key: ObjectKey(chat),
                    stream: _player?.stream.videoParams,
                    initialData: _player?.state.videoParams,
                    builder: (context, snapshot) => LiveChatOverlay(
                      chat: chat,
                      store: widget.store,
                      lift: _panels.lift,
                      canLift: canLift,
                      video: snapshot.hasData
                          ? videoDisplaySize(snapshot.requireData)
                          : null,
                    ),
                  ),
                if (!mini && !_controlsLocked)
                  StreamBuilder<bool>(
                    key: ObjectKey(_player),
                    stream: _player?.stream.playing,
                    builder: (context, _) => StreamBuilder<bool>(
                      stream: _player?.stream.buffering,
                      builder: (context, _) => _topBar(context),
                    ),
                  ),
                if (!mini &&
                    _manual.recording &&
                    (_controlsLocked || !_topVisible))
                  const IgnorePointer(
                    child: SafeArea(
                      child: Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                            '● REC',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFFFF7777),
                              shadows: [
                                Shadow(color: Colors.black, blurRadius: 5),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if ((!mini || _pip.window) && _state == _LiveState.loading)
                  _progressView(mini ? null : _statusLabel),
                if (!mini && _state == _LiveState.error) _errorView(),
                if (!mini && _state == _LiveState.playing && _playingAudioOnly)
                  const Center(child: _AudioOnlyBadge()),
                if (_player case final Player player
                    when !mini && _state == _LiveState.playing)
                  LivePanelTranslation(
                    lift: _panels.lift,
                    enabled: canLift,
                    child: StreamBuilder<bool>(
                      stream: player.stream.buffering,
                      initialData: player.state.buffering,
                      builder: (context, snapshot) => snapshot.data == true
                          ? _progressView(tr('缓冲中'), audio: _playingAudioOnly)
                          : const SizedBox.shrink(),
                    ),
                  ),
                if (!mini && _showSuperChat)
                  SafeArea(
                    child: Align(
                      alignment: const Alignment(0.85, 0.3),
                      child: _superChatPanel(),
                    ),
                  ),
                if (!mini && !_controlsLocked && hasPlayback)
                  ValueListenableBuilder<bool>(
                    valueListenable: _panels.visible,
                    builder: (_, open, child) => LiveControlBar(
                      top: false,
                      visible: _showControls && !open,
                      child: child!,
                    ),
                    child: StreamBuilder<bool>(
                      key: ObjectKey(_player),
                      stream: _player?.stream.playing,
                      initialData: _player?.state.playing,
                      builder: (context, snapshot) =>
                          _controls(snapshot.data == true),
                    ),
                  ),
                if (!mini && _controlsLocked)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Material(
                          color: Colors.black54,
                          shape: const CircleBorder(),
                          child: LiveControlButton(
                            focusNode: _unlockFocus,
                            icon: Icons.lock_open_rounded,
                            label: tr('解锁屏幕'),
                            onTap: _toggleControlsLock,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_gestureValue case final value?
                    when !mini && _gesture != null)
                  Center(
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .62),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _gesture == _LiveGesture.brightness
                                  ? Icons.brightness_6_rounded
                                  : _muted
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${(value * 100).round()}%',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_channelInput.isNotEmpty && !mini)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: IgnorePointer(
                        child: Container(
                          margin: EdgeInsets.only(
                            top: _toastMessage.isEmpty ? 72 : 132,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .72),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            tr('频道 {0}', [_channelInput]),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_toastMessage.isNotEmpty && !mini)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(
                          top: 68,
                          left: 16,
                          right: 16,
                        ),
                        child: IgnorePointer(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: .76),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: .14),
                                ),
                              ),
                              child: Text(
                                _toastMessage,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (desktopMini) _miniControls(),
                if (mini && Platform.isIOS && _pip.systemWindowActive)
                  Center(
                    child: FilledButton(
                      onPressed: () => unawaited(_pip.enter(_aspectRatio)),
                      child: Text(tr('返回播放器')),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    final favorite = _channels.favorites.any((item) => item.key == _entry.key);
    final color = switch (_state) {
      _LiveState.error => const Color(0xFFFF8888),
      _LiveState.loading => const Color(0xFFFFD18A),
      _LiveState.playing when _player?.state.buffering == true => const Color(
        0xFFFFD18A,
      ),
      _LiveState.playing when _player?.state.playing == false => Colors.white70,
      _LiveState.playing => Theme.of(context).colorScheme.primary,
    };
    Widget title({bool compact = false}) => LiveTitle(
      title: _channels.organization.displayName(_entry),
      subtitle: [
        widget.sourceName,
        if (widget.room.nick.isNotEmpty && widget.room.nick != widget.room.name)
          widget.room.nick,
      ].join(' · '),
      status: _statusLabel,
      statusColor: color,
      recording: _manual.recording,
      compact: compact,
    );
    return ValueListenableBuilder<bool>(
      valueListenable: _panels.visible,
      builder: (context, open, child) => Stack(
        fit: StackFit.expand,
        children: [
          LiveControlBar(
            top: true,
            visible: _topVisible && !open,
            child: child!,
          ),
          if (open)
            LivePanelInformation(panels: _panels, child: title(compact: true)),
        ],
      ),
      child: Row(
        children: [
          LiveControlButton(
            icon: Icons.arrow_back_rounded,
            label: tr('返回'),
            onTap: () => Navigator.of(context).maybePop(),
          ),
          Expanded(
            child: Tooltip(
              message: tr('播放信息'),
              child: InkWell(
                focusNode: _statusFocus,
                focusColor: Colors.white30,
                borderRadius: BorderRadius.circular(10),
                onTap: _openInsights,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    heightFactor: 1,
                    child: title(),
                  ),
                ),
              ),
            ),
          ),
          LiveControlButton(
            icon: favorite ? Icons.star_rounded : Icons.star_border_rounded,
            label: favorite ? tr('取消收藏') : tr('收藏频道'),
            active: favorite,
            onTap: _toggleFavorite,
          ),
          LiveControlButton(
            focusNode: _channelsFocus,
            icon: Icons.format_list_bulleted_rounded,
            label: tr('切换频道'),
            onTap: _openChannelSwitcher,
            onLongPress: _recallChannel,
            hint: tr('长按返回上一频道'),
          ),
          if (_videoReady && !_television && _pip.available)
            LiveControlButton(
              icon: Icons.picture_in_picture_alt_rounded,
              label: tr('小窗播放'),
              onTap: _enterMini,
            ),
          LiveControlButton(
            focusNode: _moreFocus,
            icon: Icons.more_horiz_rounded,
            label: tr('更多设置'),
            onTap: _openMoreSheet,
          ),
        ],
      ),
    );
  }

  Widget _controls(bool playing) => LivePlaybackControls(
    playing: playing,
    muted: _muted,
    onPlayPause: _togglePlay,
    onMute: _toggleMute,
    onSkip: _channels.channels.length > 1 ? _switchRelative : null,
    returnLive: _shift == null
        ? null
        : LiveTimeshiftReturnButton(controller: _shift!),
    quality: _qualityControl(),
    line: _lineControl(),
    chat: _chat == null
        ? null
        : LiveControlButton(
            icon: _showChat ? Icons.chat_rounded : Icons.chat_outlined,
            label: _showChat ? tr('隐藏直播弹幕') : tr('显示直播弹幕'),
            active: _showChat,
            onTap: _toggleChat,
            size: 21,
          ),
    fullscreen: _television
        ? null
        : LiveControlButton(
            icon: _fullscreen
                ? Icons.fullscreen_exit_rounded
                : Icons.fullscreen_rounded,
            label: _fullscreen
                ? tr('退出全屏')
                : desktopPlatform
                ? tr('全屏')
                : (_portraitOverride ?? _portraitStream)
                ? tr('竖屏全屏')
                : tr('横屏播放'),
            size: 30,
            onTap: _toggleFullscreen,
          ),
  );

  LiveStreamLabel? _qualityControl() {
    if (_qualityError case final error?) {
      return _streamControl(
        tr('重试画质'),
        focus: _qualityFocus,
        tooltip: error,
        retry: true,
        onTap: _loadQualities,
      );
    }
    final label = _qualityLabel;
    if (label == null) return null;
    if (_qualities.isEmpty) return _streamControl(label, focus: _qualityFocus);
    final title = tr('选择清晰度');
    return _streamControl(
      label,
      focus: _qualityFocus,
      tooltip: title,
      onTap: () async {
        final id = await _pickStreamOption<String>(
          title: title,
          trigger: _qualityFocus,
          selected: _strategy.manual,
          options: {
            '': tr('自动'),
            for (final quality in _qualities) quality.id: quality.label,
          },
        );
        if (id != null &&
            (id.isEmpty || _qualities.any((item) => item.id == id))) {
          _chooseQuality(id);
        }
      },
    );
  }

  LiveStreamLabel? _lineControl() {
    final index = _lineIndex;
    if (index == null) return null;
    final label = tr('线路 {0}', [index]);
    if (_streams.length <= 1) return _streamControl(label, focus: _lineFocus);
    final title = tr('切换线路');
    return _streamControl(
      label,
      focus: _lineFocus,
      tooltip: title,
      onTap: () async {
        final stream = await _pickStreamOption<LiveMedia>(
          title: title,
          trigger: _lineFocus,
          selected: _current,
          options: {
            for (final (index, stream) in _streams.indexed)
              stream: _streamTitle(stream, index),
          },
        );
        if (stream != null && _streams.contains(stream)) {
          await _chooseLine(stream);
        }
      },
    );
  }

  Future<T?> _pickStreamOption<T extends Object>({
    required String title,
    required FocusNode trigger,
    required T? selected,
    required Map<T, String> options,
  }) => _openCompactPanel<T>(
    channels: false,
    trigger: trigger,
    streamGeneration: _generation,
    show: (anchor, _) => showLivePanel<T>(
      context,
      compact: anchor,
      title: title,
      builder: (_) => LiveStreamChoices<T>(
        title: title,
        options: options,
        selected: selected,
      ),
    ),
  );

  LiveStreamLabel _streamControl(
    String label, {
    required FocusNode focus,
    String? tooltip,
    VoidCallback? onTap,
    bool retry = false,
  }) {
    final hint = [
      tooltip ?? tr('线路与画质策略'),
      if (onTap != null) tr('长按打开线路与画质策略'),
    ].join(' · ');
    void strategy() => _openTools(_PlayerSection.policy, trigger: focus);
    return LiveStreamLabel(
      label,
      retry: retry,
      menu: (child) => Semantics(
        button: true,
        hint: hint,
        child: Tooltip(
          message: hint,
          excludeFromSemantics: true,
          triggerMode: TooltipTriggerMode.manual,
          child: InkWell(
            focusNode: focus,
            focusColor: Colors.white30,
            onTap: onTap ?? strategy,
            onLongPress: strategy,
            borderRadius: BorderRadius.circular(10),
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _video(VideoController controller, bool mini) {
    final cached = _surface;
    final video =
        cached != null &&
            identical(cached.controller, controller) &&
            cached.fit == _fit
        ? cached
        : Video(
            key: ObjectKey(controller),
            controller: controller,
            controls: NoVideoControls,
            fill: Colors.black,
            fit: _fit,
            pauseUponEnteringBackgroundMode: false,
          );
    _surface = video;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return ValueListenableBuilder<Rect?>(
      valueListenable: controller.rect,
      builder: (context, rect, _) => VideoViewport(
        zoom: _videoZoom,
        mini: mini,
        fit: (box) => rect != null && _fit == BoxFit.cover
            ? fittedVideoBox(rect.size, box, _fit)
            : box,
        builder: (scaledBox, _) {
          if (VideoEnhancement.supported &&
              identical(controller, _controller)) {
            VideoOutputCoordinator.requestLive(
              controller,
              widget.store,
              scaledBox * ratio,
              _fit,
              visible: _videoReady && !mini && _foreground,
              report: _reportEnhancement,
            );
          }
          return video;
        },
      ),
    );
  }

  void _reportEnhancement(Player player, VideoEnhancement mode) {
    if (!mounted || player != _player || mode == _activeEnhancement) return;
    _activeEnhancement = mode;
    _refreshSettings();
  }

  Future<void> _setEnhancement(VideoEnhancement mode) async {
    if (!_usable) return;
    try {
      await widget.store.setPlaybackPreferences(
        widget.store.playbackPreferences.copyWith(liveVideoEnhancement: mode),
      );
    } catch (_) {
      if (mounted && !_switchingChannel) _snack(tr('保存失败'));
    }
  }

  bool get _canEnhance => _videoReady && VideoEnhancement.supported;
  bool get _canShowSuperChat => _superChatAvailable || _superChatError != null;
  bool get _hasFavorites => _channels.favorites.isNotEmpty;

  List<LiveTool> _tools(bool television) => [
    LiveTool.reconnect,
    LiveTool.lock,
    if (!television && !desktopPlatform) LiveTool.rotate,
    if (_manual.busy) LiveTool.stop else if (_canRecord) LiveTool.record,
    if (liveRoomShareUrl(widget.source, widget.room) != null) LiveTool.share,
    if (_hasFavorites) LiveTool.favorite,
  ];

  Future<void> _openMoreSheet() async {
    final changes = Listenable.merge([widget.store, _settingsChanges]);
    var closing = false;
    var recordingOptions = false;
    final action = await _openCompactPanel<LiveTool>(
      channels: false,
      show: (anchor, active) => showLivePanel<LiveTool>(
        context,
        compact: anchor,
        title: tr('更多设置'),
        builder: (_) => ListenableBuilder(
          listenable: changes,
          builder: (sheet, _) {
            if (!mounted) return const SizedBox.shrink();
            bool current() =>
                !closing &&
                active() &&
                sheet.mounted &&
                ModalRoute.isCurrentOf(sheet) == true;
            void finish() {
              closing = true;
              Navigator.pop(sheet);
            }

            return LiveSettings(
              tools: _tools(AppScope.of(sheet).television),
              onRecordingOptions: () {
                if (!current()) return;
                recordingOptions = true;
                finish();
              },
              fit: _fit,
              videoZoom: _videoReady ? _videoZoom : null,
              onFit: (fit) {
                if (current() && _fit != fit) _setLiveState(() => _fit = fit);
              },
              activeEnhancement: _activeEnhancement,
              selectedEnhancement: widget
                  .store
                  .playbackPreferences
                  .liveVideoEnhancement
                  .forOptions(VideoEnhancement.options(exo: false)),
              onEnhancement: _canEnhance
                  ? (mode) {
                      if (!current() || !_canEnhance) return;
                      finish();
                      unawaited(_setEnhancement(mode));
                    }
                  : null,
              backgroundAudio: _backgroundAudio,
              onBackgroundAudio: (enabled) {
                if (!current()) return;
                _setLiveState(() => _backgroundAudio = enabled);
                unawaited(_syncBackground());
              },
              sleepMinutes: _sleepMinutes,
              onSleep: (minutes) {
                if (!current()) return;
                finish();
                _setSleepTimer(minutes);
              },
              superChat: _showSuperChat,
              onSuperChat: _canShowSuperChat
                  ? (enabled) {
                      if (current() && _canShowSuperChat) {
                        _setSuperChat(enabled);
                      }
                    }
                  : null,
            );
          },
        ),
      ),
    );
    if (!_usable) return;
    if (recordingOptions) {
      await _openTools(_PlayerSection.recording);
      return;
    }
    if (action == null || !_tools(_television).contains(action)) {
      return;
    }
    switch (action) {
      case LiveTool.reconnect:
        _reconnect();
      case LiveTool.lock:
        _toggleControlsLock();
      case LiveTool.favorite:
        _nextFavorite();
      case LiveTool.rotate:
        _toggleOrientationOverride();
      case LiveTool.record:
        if (!_manual.busy) await _startManual();
      case LiveTool.stop:
        if (_manual.busy) await _manual.stop();
      case LiveTool.share:
        await _shareRoom();
        if (mounted && (_television || desktopPlatform)) {
          _restoreFocus(_moreFocus);
        }
    }
  }

  Widget _superChatPanel() {
    return IgnorePointer(
      child: Container(
        width: 240,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_superChatError case final error?)
              Flexible(
                child: Text(
                  error,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white),
                ),
              )
            else if (_superChats.isEmpty)
              Text(tr('暂无超级留言'), style: const TextStyle(color: Colors.white70)),
            for (final item in _superChats)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    [
                      item.amount,
                      item.user,
                      item.text,
                    ].where((part) => part.isNotEmpty).join(' · '),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.amberAccent),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _progressView(String? label, {bool audio = false}) => IgnorePointer(
    child: Align(
      alignment: audio ? const Alignment(0, .34) : Alignment.center,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xD9182328),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              if (label != null) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );

  Widget _errorView() => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 72, 20, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.signal_wifi_off_rounded,
                  size: 36,
                  color: playerTheme(context).colorScheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  _error,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
                if (_errorHint.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    _errorHint,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ],
                if (widget.statusWarning case final warning?) ...[
                  const SizedBox(height: 6),
                  Text(
                    warning,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _reconnect,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(tr('重新连接')),
                ),
                if (_strategy.manual.isNotEmpty)
                  TextButton(
                    onPressed: () {
                      if (!_usable || _state != _LiveState.error) return;
                      _strategy.pin(null);
                      _strategy.configure(selected: '');
                      unawaited(_rememberRoom(quality: '', line: ''));
                      _reconnect();
                    },
                    child: Text(tr('恢复自动画质')),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _AudioOnlyBadge extends StatelessWidget {
  const _AudioOnlyBadge();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .45),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: Colors.white.withValues(alpha: .14)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.graphic_eq_rounded,
          color: Theme.of(context).colorScheme.primary,
        ),
        const SizedBox(width: 8),
        Text(
          tr('纯音频直播'),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}
