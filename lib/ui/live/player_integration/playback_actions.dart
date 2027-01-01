part of '../live_player_page.dart';

extension _PlaybackActions on _LivePlayerPageState {
  void _prepareActions() {
    _manual = LiveManualRecording(
      allowed: () => _usable && _directory?.allowsRecording(_entry) == true,
      changed: () {
        if (!_usable) return;
        _setLiveState(() {});
        if (!_manual.busy) unawaited(_shift?.refresh());
      },
      report: (event) => _snack(switch (event) {
        ManualRecordingEvent.busy => tr('录制被占用，未启动'),
        ManualRecordingEvent.denied => tr('当前用户或频道没有录制权限'),
        ManualRecordingEvent.unavailable => tr('站源未返回可录制的直播线路'),
        ManualRecordingEvent.finished => tr('请在录制中心查看结果'),
        ManualRecordingEvent.failed => tr('录制请求失败，请检查录制中心'),
        ManualRecordingEvent.stopFailed => tr('无法确认已停止，请检查录制中心'),
      }),
    );
    _insights = LiveInsightsSampler(
      isUsable: () =>
          _usable && _state == _LiveState.playing && _player != null,
      playbackReader: () async => LivePlaybackReading.fromPlayer(
        _player!,
        media: _current!,
        lineLabel: _lineIndex == null ? '' : tr('线路 {0}', [_lineIndex!]),
      ),
      trafficReader: () => LiveTrafficReading.fromPlayer(_player!),
    )..addListener(_sampledNetwork);
    _audio = LiveAudioController(
      isUsable: () => _usable && !_pip.shown && !_userPaused,
      allowsSource: (media) =>
          _streams.contains(media) && playableLiveMedia(media),
      selectSource: (media) async =>
          await _switchStream(media) && _playingAudioOnly,
      selectAudioTrack: () => _setTrackOnly(true),
      restoreVideoAction: _restoreVideo,
    );
  }

  bool get _canRecord =>
      _usable &&
      !_centerOpen &&
      _player != null &&
      _state == _LiveState.playing &&
      _current != null &&
      _directory?.allowsRecording(_entry) == true;

  bool get _recordingBusy => _manual.busy || _directory?.busy == true;

  bool _blocksRecording() =>
      _usable &&
      (_shifted ||
          _shift?.busy == true ||
          (_userPaused && _shift?.canReturn == true) ||
          (_shift != null && _shift!.buffer != TimeshiftBuffer.off));

  void _recordingChanged() {
    if (!_started || !_usable) return;
    final busy = _directory?.busy == true;
    if (_serviceBusy == busy) return;
    _serviceBusy = busy;
    if (busy) _replayCheck = null;
    _refreshSettings();
    unawaited(_shift?.refresh());
  }

  Future<void> _startManual({int? minutes}) async {
    final service = _directory;
    if (service == null || !_canRecord) {
      _snack(tr('当前用户或频道没有录制权限'));
      return;
    }
    if (_recordingBusy || service.multiview) {
      _snack(tr('录制被占用，未启动'));
      return;
    }
    if (!_canReplace || _audioBusy) {
      _snack(tr('请先恢复播放并返回实时'));
      return;
    }
    final generation = _generation;
    final deadline = minutes == null
        ? null
        : DateTime.now().toUtc().add(Duration(minutes: minutes));
    await _manual.start((request) async {
      final shift = _shift;
      await shift?.refresh();
      if (!_accepts(generation) ||
          !identical(service, _directory) ||
          !_canRecord ||
          !_canReplace ||
          _audioBusy ||
          _manual.stopping ||
          !_foreground ||
          (shift != null && shift.buffer != TimeshiftBuffer.off)) {
        return LiveScheduleRefusal.denied;
      }
      return service.startManual(
        _channels.original(_entry),
        request: request,
        quality: _quality,
        stopAt: deadline,
      );
    });
  }

  Future<void> _showCenter() async {
    if (!_usable ||
        _centerOpen ||
        _pip.shown ||
        _miniTransition ||
        _pausing ||
        _audioBusy ||
        _shift?.busy == true ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (_directory?.canRecord != true) {
      _snack(tr('当前用户或频道没有录制权限'));
      return;
    }
    _centerOpen = true;
    _replayCheck = null;
    _flow.visible = false;
    _health?.reset();
    _syncMini();
    try {
      await _syncBackground();
      await _drained;
      if (!_usable ||
          !_foreground ||
          _player?.state.playing == true ||
          _pip.shown ||
          _directory?.canRecord != true ||
          !mounted ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      await showLiveRecordingCenter(context);
    } finally {
      _centerOpen = false;
      if (_usable) {
        _flow.visible = _foreground || _pip.active;
        _health?.reset();
        unawaited(_syncBackground());
        _syncMini();
        _restoreFocus(_statusFocus);
      }
    }
  }

  void _accessChanged() {
    if (_disposed || _revoked) return;
    _channels = _readChannels();
    if (!_flow.usable) {
      _revoke();
      return;
    }
    _flow.recall.retain(_channels.allows);
    if (!widget.store.canDownload ||
        _directory?.allowsRecording(_entry) != true) {
      _replayCheck = null;
      _replayAllowed = false;
      if (_manual.busy) unawaited(_manual.stop());
      if (_shifted) {
        _showError(tr('权限或频道不可用，已停止播放'));
        return;
      }
    }
    if (_usable) _setLiveState(() {});
  }

  void _revoke() {
    if (_revoked || _disposed) return;
    _revoked = true;
    _dismissPanel?.call();
    _dismissShare();
    _flow.close(revoked: true);
    _manual.close();
    _probe.cancel();
    _sleepTimer?.cancel();
    _channelInputTimer?.cancel();
    _superChatTimer?.cancel();
    _toastTimer?.cancel();
    unawaited(LiveNetworkBinding.shared.remove(_networkChanged));
    _pip.removeListener(_miniChanged);
    if (_pip.onAction == _miniAction) {
      _pip.onAction = null;
      _pip.clear();
      if (_miniRequested && _pip.window) unawaited(_restoreMini());
    }
    unawaited(_releasePlayer());
    _setLiveState(() {
      _chat = null;
      _current = null;
      _streams = const [];
      _strategy.candidates = const [];
      _measurements = null;
      _state = _LiveState.error;
    });
  }

  void _finishObservation(bool failed) {
    final observation = _observation;
    _observation = null;
    if (observation == null || !_usable) return;
    _strategy.selector.record(observation.finish(failure: failed));
  }

  void _sampledNetwork() {
    if (!_usable || !_insights.running) return;
    final sample = _insights.state;
    if (sample.sampledAt != null && sample.network != _strategy.network) {
      _networkChanged(sample.network);
    }
  }

  void _networkChanged(LiveNetworkStatus status) {
    if (!_usable) return;
    final previous = _strategy.network;
    _strategy.network = status;
    _flow.offline =
        status.monitorsNetwork && status.type == LiveNetworkType.offline;
    if (_initializing) return;
    _insights.updateNetwork(status);
    if (previous.type != status.type ||
        previous.connected != status.connected) {
      _health?.reset();
      _cancelProbe();
      if (previous.isCellular != status.isCellular &&
          _strategy.saver.mobileQualityLimitEnabled) {
        _pendingLimit = true;
      }
    }
    unawaited(_syncBackground());
  }

  Future<void> _syncBackground() async {
    if (!_usable || _initializing) return;
    final covered = _covered;
    if (covered && _state == _LiveState.loading && _player != null) {
      _flow.begin();
      _deferredOpen = true;
      final release = _releasePlayer();
      _setLiveState(() {});
      await release;
      return;
    }
    if (_deferredOpen && !covered && !_userPaused) {
      unawaited(_connect(recover: _current != null));
      return;
    }
    _flow.resume();
    final player = _player;
    if (player == null || _state != _LiveState.playing || _pausing) return;
    if ((_flow.held != covered || _flow.covering) && !_userPaused) {
      await _flow.cover(
        covered,
        setPaused: (pause) => pause ? player.pause() : player.play(),
        onFailure: () {
          if (!identical(player, _player)) return;
          _showError(covered ? tr('无法暂停播放，已停止直播') : tr('无法恢复播放，请重新连接'));
        },
      );
      if (!_usable ||
          !identical(player, _player) ||
          _pausing ||
          _flow.covering) {
        return;
      }
      _flow.resume();
    }
    if (_covered || _userPaused) return;
    if (_pendingLimit &&
        _flow.canMonitor &&
        !_audioBusy &&
        !_playingAudioOnly &&
        !_replaying &&
        !_pip.shown) {
      _applyLimit();
    }
    unawaited(_syncScreenAudio());
  }

  Future<void> _setPaused(bool paused, {bool sleep = false}) async {
    if (!_usable || (!sleep && _covered)) return;
    if (sleep &&
        (_state == _LiveState.loading ||
            _pausing ||
            _flow.covering ||
            _shift?.busy == true)) {
      _flow.userPaused = true;
      _showError(tr('定时关闭：已暂停播放'));
      return;
    }
    final player = _player;
    if (_pausing ||
        _flow.covering ||
        player == null ||
        _state != _LiveState.playing) {
      return;
    }
    final generation = _generation;
    _pausing = true;
    _health?.reset();
    try {
      final shift = _shift;
      if (shift != null) {
        if (!await shift.setPaused(paused)) throw StateError('transport');
      } else {
        await (paused ? player.pause() : player.play());
      }
      if (!_accepts(generation) || !identical(player, _player)) return;
      _flow.userPaused = paused;
      _refreshSettings();
      if (sleep) _snack(tr('定时关闭：已暂停播放'));
    } catch (_) {
      if (!_accepts(generation)) return;
      if (sleep) {
        _flow.userPaused = true;
        _showError(tr('定时关闭：已暂停播放'));
      } else {
        _snack(tr('无法恢复播放，请重新连接'));
      }
    } finally {
      _pausing = false;
      if (_usable) unawaited(_syncBackground());
    }
  }

  bool get _replaying => _shifted || _shift?.busy == true || _checkingReplay;
  bool get _canReplace =>
      _usable &&
      !_covered &&
      _state == _LiveState.playing &&
      _player != null &&
      !_userPaused &&
      !_pausing &&
      !_flow.covering &&
      !_replaying &&
      !_miniTransition &&
      !_pip.shown;

  Future<void> _prepareTimeshift(
    Player player,
    LiveMedia media,
    int generation,
  ) async {
    final native = MpvTimeshift.forPlayer(player);
    if (native == null) return;
    bool owns() => _accepts(generation) && identical(_player, player);
    final channel = _channels.original(_entry);
    final engine = MpvTimeshift(
      read: native.read,
      write: native.write,
      position: native.position,
      setPaused: native.setPaused,
      seek: (position) async {
        if (!owns() ||
            !_foreground ||
            _covered ||
            _pip.shown ||
            _flow.covering ||
            !_replayAllowed ||
            _recordingBusy ||
            _directory?.allowsRecording(channel) != true) {
          throw StateError('stale');
        }
        _shifted = true;
        _health?.reset();
        await native.seek(position);
      },
    );
    _replayAllowed =
        channel.source == importedLiveSource &&
        _directory?.allowsRecording(channel) == true;
    final shift = _shift = LiveTimeshiftController(
      store: widget.store,
      profileEpoch: _flow.recall.epoch,
      channel: channel,
      media: media,
      engine: engine,
      repository:
          _strategy.policy.buffer.demuxerMaxBytes <=
              TimeshiftBuffer.maxForwardBytes
          ? _repository
          : null,
      quality: _quality,
      current: owns,
      mode: () {
        if (_directory?.canRecord != true || _streamFailure.terminal) {
          return TimeshiftMode.restricted;
        }
        if (_recordingBusy) return TimeshiftMode.recording;
        if (_strategy.settings.mode == LiveAdaptiveMode.fastest) {
          return TimeshiftMode.lowLatency;
        }
        if (_state == _LiveState.playing &&
            (!_replayAllowed ||
                !_foreground ||
                _covered ||
                _pip.shown ||
                _flow.covering)) {
          return TimeshiftMode.restricted;
        }
        return TimeshiftMode.normal;
      },
      onUserPaused: (paused) {
        if (!owns()) return;
        if (!paused && _userPaused && _shift?.window != null) _shifted = true;
        _flow.userPaused = paused;
      },
      onReleaseRequired: () {
        if (owns()) _showError(tr('无法恢复播放，请重新连接'));
      },
      reopenLive: () async {
        if (!owns() ||
            _state != _LiveState.playing ||
            _streamFailure.terminal) {
          return false;
        }
        _flow.userPaused = false;
        await _connect(manual: true);
        return _accepts(generation + 1) &&
            _state == _LiveState.playing &&
            _player != null;
      },
    );
    _candidateReplay = shift.mode != TimeshiftMode.restricted;
    await shift.prepareForOpen();
  }

  bool get _canVerifyReplay =>
      _usable &&
      _foreground &&
      !_covered &&
      !_flow.covering &&
      !_pip.shown &&
      !_streamFailure.terminal &&
      _candidateReplay &&
      !_replayAllowed &&
      _state == _LiveState.playing &&
      _entry.source != importedLiveSource &&
      _strategy.settings.mode != LiveAdaptiveMode.fastest &&
      !_recordingBusy &&
      _directory?.allowsRecording(_entry) == true;

  Future<void> _verifyReplay() async {
    final media = _current;
    final shift = _shift;
    if (!_usable ||
        !_canVerifyReplay ||
        _checkingReplay ||
        media == null ||
        shift == null) {
      return;
    }
    final check = Object();
    _setLiveState(() => _replayCheck = check);
    var allowed = false;
    try {
      final authorized = await _repository
          .liveRecordingMedia(widget.source, widget.room.id, quality: _quality)
          .timeout(const Duration(seconds: 5));
      allowed = matchesTimeshiftMedia(media, authorized);
    } catch (_) {
      allowed = false;
    }
    if (!_usable ||
        !identical(check, _replayCheck) ||
        !identical(shift, _shift)) {
      return;
    }
    _setLiveState(() {
      _replayCheck = null;
      _replayAllowed = allowed && _canVerifyReplay;
      _replayDenied = !_replayAllowed;
    });
    await shift.refresh();
  }

  Future<void> _rewind(TimeshiftStep step) async {
    final shift = _shift;
    if (shift == null || !shift.canRewind(step)) {
      await _openTools(_PlayerSection.replay);
      return;
    }
    _health?.reset();
    if (!await shift.rewind(step) && identical(shift, _shift)) {
      _snack(tr('回退失败，请返回实时'));
    }
  }

  Future<void> _goLive() async {
    final shift = _shift;
    if (shift != null && shift.canReturn && !shift.busy) {
      await shift.goLive();
    }
  }

  Future<bool> _setTrackOnly(bool enabled) async {
    final player = _player;
    if (!_canReplace || player == null || _current == null) return false;
    final reading = LivePlaybackReading.fromPlayer(player, media: _current!);
    if (enabled && (!reading.hasAudioTrack || !reading.hasVideoTrack)) {
      return false;
    }
    try {
      await player.setVideoTrack(enabled ? VideoTrack.no() : VideoTrack.auto());
      if (!_usable || !identical(_player, player)) return false;
      if ((player.state.track.video.id == 'no') != enabled) return false;
      _setLiveState(() {
        _playingAudioOnly = _trackOnly = enabled;
        _showControls = true;
      });
      _syncMini();
      unawaited(_insights.sample(force: true));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _restoreVideo() async {
    if (!_canReplace) return false;
    if (_trackOnly) return _setTrackOnly(false);
    if (!_playingAudioOnly) return true;
    final video = _strategy
        .order()
        .where((media) => !media.likelyAudioOnly && !identical(media, _current))
        .firstOrNull;
    return video != null && await _switchStream(video) && !_playingAudioOnly;
  }

  Future<void> _changeAudio(bool enabled) async {
    if (!_canReplace || _audioBusy) return;
    _setLiveState(() => _audioBusy = true);
    try {
      final result = enabled
          ? await _audio.selectAudio(_streams)
          : await _audio.restoreVideo();
      if (!_usable) return;
      if (result.action == LiveAudioAction.unavailable) {
        if (enabled && await _setTrackOnly(true)) {
          _manualTrack = true;
        } else {
          _snack(tr('当前线路无法切换音频或视频'));
        }
      } else if (!enabled) {
        _manualTrack = false;
        final pinned = _strategy.selector.pinnedLineKey;
        if (_strategy.candidates.any(
          (item) => !item.hasVideo && item.key == pinned,
        )) {
          _savePin(null);
        }
      }
    } finally {
      if (_usable) {
        _setLiveState(() => _audioBusy = false);
        unawaited(_syncBackground());
      }
    }
  }

  Future<void> _syncScreenAudio() async {
    if (!_canReplace || _audioBusy) return;
    final status = _strategy.network;
    final off = status.screenOff;
    final shouldUseAudio =
        off == true && _backgroundAudio && _strategy.saver.audioOnlyOnScreenOff;
    if (!shouldUseAudio) _screenAttempted = false;
    if (shouldUseAudio && (_playingAudioOnly || _screenAttempted) ||
        !shouldUseAudio && !_audio.automaticAudio) {
      return;
    }
    _screenAttempted = shouldUseAudio;
    _setLiveState(() => _audioBusy = true);
    try {
      await _audio.syncScreenState(
        screenOff: shouldUseAudio,
        userPaused: _userPaused,
        backgroundPlaybackAllowed: _backgroundAudio,
        settings: _strategy.saver,
        streams: _streams,
      );
    } finally {
      if (_usable) {
        _setLiveState(() => _audioBusy = false);
        if (_strategy.network.screenOff != off) unawaited(_syncScreenAudio());
        if (!_playingAudioOnly && _pendingLimit) _applyLimit();
      }
    }
  }

  void _applyLimit() {
    if (!_usable) return;
    if (!_canReplace || _playingAudioOnly || _audioBusy || _flow.offline) {
      _pendingLimit = true;
      return;
    }
    _pendingLimit = false;
    final old = _quality;
    _strategy.configure();
    if (_current case final media?) {
      _strategy.playing(media);
    }
    if (old != _quality) unawaited(_connect());
  }

  Future<void> _saveSaver(LiveDataSaverSettings next) async {
    if (!_usable) return;
    final before = _strategy.saver;
    if (next.mobileQualityLimitEnabled && next.mobileQualityRank == null) {
      next = next.copyWith(
        mobileQualityRank: _strategy.limits.lastOrNull?.rank,
      );
    }
    _setLiveState(() => _strategy.saver = next);
    try {
      await saveLiveDataSaver(widget.store, next);
    } catch (_) {
      if (_usable && identical(_strategy.saver, next)) {
        _setLiveState(
          () => _strategy.saver = readLiveDataSaver(widget.store.liveLibrary),
        );
        _snack(tr('保存失败'));
      }
      return;
    }
    if (!_usable || !identical(next, _strategy.saver)) return;
    if (_strategy.network.isCellular &&
        (before.mobileQualityLimitEnabled != next.mobileQualityLimitEnabled ||
            before.mobileQualityRank != next.mobileQualityRank)) {
      _applyLimit();
    }
    unawaited(_syncBackground());
  }

  void _savePin(LiveMedia? media) {
    _strategy.pin(media);
    _refreshSettings();
    unawaited(_rememberRoom(line: _strategy.selector.pinnedLineKey ?? ''));
  }

  void _chooseQuality(String id) {
    if (!_canReplace || _audioBusy) {
      _snack(tr('请先恢复播放并返回实时'));
      return;
    }
    if (id == _strategy.manual && id == _quality && !_playingAudioOnly) return;
    _audio.reset();
    _manualTrack = false;
    _strategy.pin(null);
    _strategy.configure(selected: id);
    unawaited(_rememberRoom(quality: id, line: ''));
    unawaited(_connect(manual: true));
  }

  Future<void> _chooseLine(LiveMedia stream) async {
    if (!_canReplace || _audioBusy) {
      _snack(tr('请先恢复播放并返回实时'));
      return;
    }
    if (!_strategy.order().contains(stream)) {
      _snack(tr('请先调整画质上限'));
      return;
    }
    final wasTrackOnly = _trackOnly;
    _setLiveState(() => _audioBusy = true);
    try {
      final switched = wasTrackOnly && identical(stream, _current)
          ? await _setTrackOnly(false)
          : await _switchStream(stream);
      if (!_usable) return;
      if (!switched || !identical(stream, _current)) {
        if (wasTrackOnly && !_playingAudioOnly) await _setTrackOnly(true);
        _snack(tr('线路切换失败'));
        return;
      }
      _audio.reset();
      _manualTrack = false;
      _savePin(stream);
    } finally {
      if (_usable) {
        _setLiveState(() => _audioBusy = false);
        unawaited(_syncBackground());
      }
    }
  }

  Future<void> _saveStrategy(LiveAdaptiveSettings settings) async {
    if (!_usable) return;
    final changedMode = _strategy.settings.mode != settings.mode;
    if (changedMode && (!_canReplace || _audioBusy)) {
      _snack(tr('请先恢复播放并返回实时'));
      return;
    }
    _setLiveState(() => _strategy.settings = settings);
    if (changedMode) {
      unawaited(_connect(manual: true));
    } else {
      _strategy.configure();
      if (_current case final media?) _strategy.playing(media);
    }
    try {
      await widget.store.updateLiveLibrary((data) {
        if (!_usable) throw StateError('stale');
        return {
          ...data,
          LiveAdaptiveSettings.storageKey: LiveAdaptiveSettings(
            mode: settings.mode,
            autoQuality: settings.autoQuality,
          ).toJson(),
        };
      });
    } catch (_) {
      _snack(tr('保存失败'));
    }
  }

  void _cancelProbe() {
    if (!_probe.running) return;
    _probe.cancel();
    if (_usable) _refreshSettings();
  }

  Future<void> _probeLines() async {
    if (_probe.running) return _cancelProbe();
    final generation = _generation;
    bool current() =>
        _accepts(generation) &&
        _foreground &&
        !_pip.shown &&
        _panels.visible.value &&
        _state == _LiveState.playing;
    if (!current()) return;
    final result = _probe.run(_strategy, current: current);
    _setLiveState(() => _measurements = null);
    final report = await result;
    if (current() && !report.cancelled) {
      _setLiveState(() => _measurements = report);
    }
  }
}
