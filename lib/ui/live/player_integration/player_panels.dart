part of '../live_player_page.dart';

enum _PlayerSection {
  info(Icons.info_outline_rounded, '播放信息'),
  policy(Icons.tune_rounded, '线路与画质策略'),
  replay(Icons.history_rounded, '时移与回看'),
  recording(Icons.fiber_manual_record_outlined, '定时录制和录制中心');

  const _PlayerSection(this.icon, this.title);
  final IconData icon;
  final String title;
}

enum _RecordingChoice {
  center,
  stop,
  fifteen(15),
  thirty(30),
  sixty(60),
  ninety(90);

  const _RecordingChoice([this.minutes]);
  final int? minutes;
}

extension _PlayerPanels on _LivePlayerPageState {
  Future<void> _openInsights() => _openTools(_PlayerSection.info);
  Future<void> _openStrategy() => _openTools(_PlayerSection.policy);

  Future<void> _openTools(_PlayerSection initial, {FocusNode? trigger}) async {
    if (!_usable || _panels.visible.value) return;
    var section = initial;
    final changes = Listenable.merge([
      _settingsChanges,
      _insights,
      widget.store,
    ]);
    var closing = false;
    int? recordingGeneration;
    final result = await _openCompactPanel<_RecordingChoice>(
      channels: false,
      trigger:
          trigger ?? (initial == _PlayerSection.info ? _statusFocus : null),
      show: (anchor, active) => showLivePanel<_RecordingChoice>(
        context,
        compact: anchor,
        title: tr(initial.title),
        builder: (_) => ListenableBuilder(
          listenable: changes,
          builder: (sheet, _) {
            bool current() =>
                !closing &&
                active() &&
                sheet.mounted &&
                ModalRoute.isCurrentOf(sheet) == true;
            if (!active()) return const SizedBox.shrink();
            final generation = _generation;
            void finish([_RecordingChoice? choice]) {
              if (!current()) return;
              closing = true;
              recordingGeneration = generation;
              Navigator.pop(sheet, choice);
            }

            final body = switch (section) {
              _PlayerSection.info => _insightsBody(sheet, current),
              _PlayerSection.policy => _toolsBody(
                sheet,
                section,
                _strategyOptions(sheet, current),
              ),
              _PlayerSection.replay => _toolsBody(sheet, section, [
                if (_canVerifyReplay) ...[
                  Text(
                    _replayDenied
                        ? tr('站源未确认当前线路的回看权限')
                        : tr('核验当前线路的回看权限，不会开始录制'),
                  ),
                  FilledButton.tonal(
                    onPressed: _checkingReplay
                        ? null
                        : () {
                            if (current()) unawaited(_verifyReplay());
                          },
                    child: Text(_checkingReplay ? tr('核验中') : tr('核验回看权限')),
                  ),
                ] else if (_shift case final shift?
                    when _state == _LiveState.playing)
                  LiveTimeshiftControls(controller: shift)
                else
                  Text(tr('当前线路不支持回看')),
              ]),
              _PlayerSection.recording => _toolsBody(
                sheet,
                section,
                _recordingOptions(finish),
              ),
            };
            return KeyboardControls(
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(
                    LogicalKeyboardKey.escape,
                    includeRepeats: false,
                  ): finish,
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Flexible(
                      child: KeyedSubtree(key: ValueKey(section), child: body),
                    ),
                    const Divider(height: 1),
                    FocusTraversalGroup(
                      policy: WidgetOrderTraversalPolicy(),
                      child: Wrap(
                        alignment: WrapAlignment.spaceEvenly,
                        children: [
                          for (final item in _PlayerSection.values)
                            Semantics(
                              selected: section == item,
                              child: IconButton(
                                style: IconButton.styleFrom(
                                  minimumSize: Size(_television ? 52 : 48, 48),
                                  overlayColor: IsleTheme.overlayInk(
                                    Theme.of(sheet),
                                  ),
                                ),
                                tooltip: tr(item.title),
                                icon: Icon(item.icon),
                                autofocus: initial == item,
                                color: section == item
                                    ? Theme.of(sheet).colorScheme.primary
                                    : null,
                                onPressed: () {
                                  if (!current() || section == item) return;
                                  _cancelProbe();
                                  section = item;
                                  _refreshSettings();
                                },
                              ),
                            ),
                          IconButton(
                            style: IconButton.styleFrom(
                              minimumSize: Size(_television ? 52 : 48, 48),
                            ),
                            tooltip: MaterialLocalizations.of(
                              sheet,
                            ).closeButtonTooltip,
                            onPressed: finish,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    _cancelProbe();
    if (!_usable || result == null) return;
    if (result == _RecordingChoice.center) {
      await _showCenter();
    } else if (result == _RecordingChoice.stop) {
      await _manual.stop();
    } else if (recordingGeneration == _generation) {
      await _startManual(minutes: result.minutes);
    } else {
      _snack(tr('播放线路已更换，请重新确认'));
    }
  }

  Widget _insightsBody(BuildContext sheet, bool Function() current) {
    final audioEnabled = _canReplace && !_audioBusy;
    final network = _strategy.network;
    final panel = MediaQuery.removePadding(
      context: sheet,
      removeTop: true,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: LiveInsightsPanel(
        state: _insights.state.withNetwork(network),
        settings: _strategy.saver,
        qualityOptions: _strategy.limits,
        onSelectAudio: audioEnabled && !_playingAudioOnly
            ? () {
                if (current()) unawaited(_changeAudio(true));
              }
            : null,
        onRestoreVideo: audioEnabled && _playingAudioOnly
            ? () {
                if (current()) unawaited(_changeAudio(false));
              }
            : null,
        onDataSaverChanged: (settings) {
          if (current()) unawaited(_saveSaver(settings));
        },
        onQualityRankChanged: (rank) {
          if (current()) {
            unawaited(
              _saveSaver(_strategy.saver.copyWith(mobileQualityRank: rank)),
            );
          }
        },
      ),
    );
    final notices = [
      if (!network.monitorsNetwork && network.type != LiveNetworkType.unknown)
        tr('无法持续监测网络，切网后请检查画质'),
      if (network.screenOff == null) tr('无法检测息屏，不能自动切换纯音频'),
    ];
    if (notices.isEmpty) return panel;
    return LayoutBuilder(
      builder: (context, bounds) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(child: panel),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: bounds.maxHeight / 3),
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                notices.join('\n'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolsBody(
    BuildContext context,
    _PlayerSection section,
    List<Widget> children,
  ) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            tr(section.title),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 12),
        ...children,
      ],
    ),
  );

  List<Widget> _strategyOptions(BuildContext sheet, bool Function() current) {
    final settings = _strategy.settings;
    final menu = _strategy.policy.menu;
    final pinned = _strategy.selector.pinnedLineKey;
    final playing = _state == _LiveState.playing && _player != null;
    final canProbe = playing && _streams.any(LiveLineProbe.supports);
    final reports = _measurements?.results;
    final colors = Theme.of(sheet).colorScheme;
    final caption = TextStyle(
      fontSize: 13,
      height: 1.3,
      color: colors.onSurfaceVariant,
    );
    return [
      LivePanelOptions<LiveAdaptiveMode>(
        options: LiveAdaptiveMode.values,
        columns: 3,
        label: (mode) => tr(menu[mode.index].labelKey),
        selected: settings.mode,
        enabled: (_) => _canReplace && !_audioBusy,
        onSelect: (mode) {
          if (current() && settings.mode != mode) {
            unawaited(_saveStrategy(settings.copyWith(mode: mode)));
          }
        },
      ),
      if (playing && !_canReplace)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(tr('请先恢复播放并返回实时'), style: caption),
        ),
      SwitchTile(
        player: true,
        title: tr('弱网自动调整画质'),
        subtitle: pinned != null
            ? tr('固定线路时暂停自动调档')
            : _qualities.length < 2
            ? tr('当前没有可切换的画质档位')
            : tr('反复卡顿时降一档，稳定后逐档恢复'),
        value: settings.autoQuality,
        onChanged: (enabled) {
          if (current()) {
            unawaited(_saveStrategy(settings.copyWith(autoQuality: enabled)));
          }
        },
      ),
      LivePanelOptions<LiveAdaptiveMenuOption>(
        options: menu
            .skip(LiveAdaptiveMode.values.length)
            .toList(growable: false),
        label: (option) =>
            option.action == LiveAdaptiveMenuAction.probeLines && _probe.running
            ? tr('取消测速')
            : tr(option.labelKey),
        enabled: (option) =>
            option.enabled &&
            switch (option.action) {
              LiveAdaptiveMenuAction.pinCurrentLine =>
                playing && _strategy.keyOf(_current) != pinned,
              LiveAdaptiveMenuAction.probeLines => canProbe,
              _ => true,
            },
        onSelect: (option) {
          if (!current()) return;
          switch (option.action) {
            case LiveAdaptiveMenuAction.pinCurrentLine:
              if (_current != null) _savePin(_current);
            case LiveAdaptiveMenuAction.restoreAutomaticLine:
              _savePin(null);
            case LiveAdaptiveMenuAction.probeLines:
              unawaited(_probeLines());
            default:
              break;
          }
        },
      ),
      const SizedBox(height: 8),
      Text(
        canProbe ? tr('仅测当前频道最多 4 条 HTTP 线路的首包耗时，结果用于下次选线') : tr('当前没有可测速的线路'),
        style: caption,
      ),
      if (_probe.running) Semantics(liveRegion: true, child: Text(tr('线路测速中'))),
      if (reports != null)
        for (final result in reports)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              tr('线路 {0}', [_streams.indexOf(result.candidate.value) + 1]),
            ),
            subtitle: Text(
              result.openDuration == null
                  ? tr('线路测速失败')
                  : tr('首包 {0} 毫秒', [result.openDuration!.inMilliseconds]),
            ),
            onTap: !result.opened || !_canReplace
                ? null
                : () {
                    if (current()) {
                      unawaited(_chooseLine(result.candidate.value));
                    }
                  },
          ),
    ];
  }

  List<Widget> _recordingOptions(ValueChanged<_RecordingChoice> finish) => [
    if (_manual.busy)
      FilledButton.tonal(
        onPressed: _manual.stopping
            ? null
            : () => finish(_RecordingChoice.stop),
        child: Text(_manual.stopping ? tr('正在停止录制') : tr('停止录制')),
      )
    else if (_recordingBusy)
      Text(tr('录制被占用，未启动'))
    else if (!_canRecord)
      Text(tr('当前用户或频道没有录制权限'))
    else if (_replaying || _userPaused)
      Text(tr('请先恢复播放并返回实时'))
    else ...[
      Text(tr('选择时长立即录制，换台或退出将停止')),
      Wrap(
        spacing: 8,
        children: [
          for (final choice in _RecordingChoice.values)
            if (choice.minutes case final minutes?)
              OutlinedButton(
                onPressed: () => finish(choice),
                child: Text(tr('{0} 分钟', [minutes])),
              ),
        ],
      ),
    ],
    const SizedBox(height: 8),
    FilledButton.tonalIcon(
      onPressed: () => finish(_RecordingChoice.center),
      icon: const Icon(Icons.video_library_outlined),
      label: Text(tr('录制中心')),
    ),
  ];
}
