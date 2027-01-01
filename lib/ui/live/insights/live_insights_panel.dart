import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../models.dart';
import '../../settings/settings_rows.dart' show SwitchTile;
import '../../theme/operation_skin.dart';
import '../live_panel.dart';
import 'live_data_saver.dart';
import 'live_insights_models.dart';
import 'live_insights_sampler.dart';

class LiveInsightsPanel extends StatelessWidget {
  const LiveInsightsPanel({
    super.key,
    required this.state,
    this.settings = const LiveDataSaverSettings(),
    this.qualityOptions = const [],
    this.onSelectAudio,
    this.onRestoreVideo,
    this.onDataSaverChanged,
    this.onQualityRankChanged,
  });

  final LiveInsightsState state;
  final LiveDataSaverSettings settings;
  final List<LiveQuality> qualityOptions;
  final VoidCallback? onSelectAudio;
  final VoidCallback? onRestoreVideo;
  final ValueChanged<LiveDataSaverSettings>? onDataSaverChanged;
  final ValueChanged<int>? onQualityRankChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final playback = state.playback;
    final width = playback?.width;
    final height = playback?.height;
    final resolution = width != null && height != null
        ? '$width × $height'
        : tr('不可用');
    final value = playback?.fps;
    final fps = value != null && value.isFinite && value > 0
        ? '${value.toStringAsFixed(value >= 10 ? 0 : 1)} fps · '
              '${playback?.fpsSource == LiveMetricSource.declared ? tr('声明值') : tr('估算')}'
        : tr('不可用');
    final codecs = [
      if (playback?.videoCodec case final codec?) 'V: $codec',
      if (playback?.audioCodec case final codec?) 'A: $codec',
    ].join(' · ').ifEmpty(tr('不可用'));
    final rows = [
      _InsightRow(tr('分辨率'), resolution),
      _InsightRow(tr('帧率'), fps),
      _InsightRow(tr('编码'), codecs),
      _InsightRow(tr('当前网速'), formatLiveSpeed(state.speedBytesPerSecond)),
      _InsightRow(tr('缓冲时长'), formatLiveBuffer(playback?.bufferAhead)),
      _InsightRow(
        tr('线路'),
        playback?.lineLabel.ifEmpty(tr('不可用')) ?? tr('不可用'),
      ),
      _InsightRow(tr('网络'), _networkLabel(state.displayNetwork)),
      _InsightRow(tr('本次总流量'), _trafficValue(state.sessionBytes, total: true)),
      _InsightRow(tr('移动流量'), _trafficValue(state.mobileBytes)),
      _InsightRow(tr('Wi-Fi 流量'), _trafficValue(state.wifiBytes)),
    ];
    final audio = playback?.audioMode ?? LiveAudioMode.unavailable;
    return Material(
      color: OperationSkin.isFrosted(Theme.of(context))
          ? Colors.transparent
          : colors.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 34,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.outline,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                tr('播放信息'),
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Column(
                    children: [
                      for (final row in rows) _InsightRowView(row: row),
                      if (state.unclassifiedBytes case final bytes?
                          when bytes > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text(
                            tr('有 {0} 无法按网络区分，已计入总流量', [_trafficValue(bytes)]),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _audioLabel(audio),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: onSelectAudio,
                      icon: const Icon(Icons.headphones_rounded),
                      label: Text(tr('选择纯音频')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: onRestoreVideo,
                      icon: const Icon(Icons.ondemand_video_rounded),
                      label: Text(tr('恢复视频')),
                    ),
                  ),
                ],
              ),
              if (onDataSaverChanged case final change?) ...[
                const SizedBox(height: 12),
                SwitchTile(
                  player: true,
                  title: tr('移动网络限制画质'),
                  subtitle: qualityOptions.isEmpty
                      ? tr('当前没有可选清晰度上限')
                      : tr('仅在识别为移动网络时生效'),
                  value: settings.mobileQualityLimitEnabled,
                  onChanged:
                      qualityOptions.isEmpty ||
                          !state.displayNetwork.canIdentifyCellular
                      ? null
                      : (enabled) => change(
                          settings.copyWith(mobileQualityLimitEnabled: enabled),
                        ),
                ),
                if (qualityOptions.isNotEmpty)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('移动网络清晰度上限')),
                    trailing: DropdownButton<int>(
                      value:
                          qualityOptions.any(
                            (quality) =>
                                quality.rank == settings.mobileQualityRank,
                          )
                          ? settings.mobileQualityRank
                          : null,
                      hint: Text(tr('未设置')),
                      items: [
                        for (final quality in qualityOptions)
                          DropdownMenuItem<int>(
                            value: quality.rank,
                            child: Text(quality.label),
                          ),
                      ],
                      onChanged:
                          onQualityRankChanged == null ||
                              !state.displayNetwork.canIdentifyCellular
                          ? null
                          : (value) {
                              if (value != null) {
                                onQualityRankChanged!(value);
                              }
                            },
                    ),
                  ),
                SwitchTile(
                  player: true,
                  title: tr('息屏时仅音频'),
                  subtitle: tr('需要允许后台播放；仅音轨不代表省流'),
                  value: settings.audioOnlyOnScreenOff,
                  onChanged: state.displayNetwork.screenOff == null
                      ? null
                      : (enabled) => change(
                          settings.copyWith(audioOnlyOnScreenOff: enabled),
                        ),
                ),
              ],
              if (!state.displayNetwork.canIdentifyCellular)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    tr('无法识别移动网络，画质限制不会自动生效'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _audioLabel(LiveAudioMode mode) => switch (mode) {
    LiveAudioMode.video => tr('当前为视频播放'),
    LiveAudioMode.dedicatedSource => tr('当前为纯音频源，正在省流'),
    LiveAudioMode.audioTrack => tr('当前仅有音轨，未确认能省流'),
    LiveAudioMode.unavailable => tr('音频信息不可用'),
  };

  String _trafficValue(int? bytes, {bool total = false}) {
    if (bytes == null) return tr('不可用');
    final value = formatLiveBytes(bytes);
    if (state.trafficSource == LiveMetricSource.estimated) {
      return total ? '$value · ${tr('估算')}' : '≈ $value';
    }
    return total ? '$value · ${tr('直播会话计量')}' : value;
  }

  String _networkLabel(LiveNetworkStatus status) => switch (status.type) {
    LiveNetworkType.wifi => tr('Wi‑Fi'),
    LiveNetworkType.cellular => tr('移动网络'),
    LiveNetworkType.ethernet => tr('以太网'),
    LiveNetworkType.vpn => tr('VPN'),
    LiveNetworkType.other => tr('其他网络'),
    LiveNetworkType.offline => tr('无网络'),
    LiveNetworkType.unknown => tr('不可用'),
  };
}

class _InsightRow {
  const _InsightRow(this.label, this.value);

  final String label;
  final String value;
}

class _InsightRowView extends StatelessWidget {
  const _InsightRowView({required this.row});

  final _InsightRow row;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              row.label,
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              row.value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> showLiveInsightsPanel(
  BuildContext context, {
  required LiveInsightsSampler sampler,
  LiveDataSaverSettings settings = const LiveDataSaverSettings(),
  List<LiveQuality> qualityOptions = const [],
  LivePanelAnchor? compact,
  VoidCallback? onSelectAudio,
  VoidCallback? onRestoreVideo,
  ValueChanged<LiveDataSaverSettings>? onDataSaverChanged,
  ValueChanged<int>? onQualityRankChanged,
}) => showLivePanel<void>(
  context,
  title: tr('播放信息'),
  compact: compact,
  builder: (_) => _LiveInsightsPanelHost(
    sampler: sampler,
    settings: settings,
    qualityOptions: qualityOptions,
    onSelectAudio: onSelectAudio,
    onRestoreVideo: onRestoreVideo,
    onDataSaverChanged: onDataSaverChanged,
    onQualityRankChanged: onQualityRankChanged,
  ),
);

class _LiveInsightsPanelHost extends StatefulWidget {
  const _LiveInsightsPanelHost({
    required this.sampler,
    required this.settings,
    required this.qualityOptions,
    this.onSelectAudio,
    this.onRestoreVideo,
    this.onDataSaverChanged,
    this.onQualityRankChanged,
  });

  final LiveInsightsSampler sampler;
  final LiveDataSaverSettings settings;
  final List<LiveQuality> qualityOptions;
  final VoidCallback? onSelectAudio;
  final VoidCallback? onRestoreVideo;
  final ValueChanged<LiveDataSaverSettings>? onDataSaverChanged;
  final ValueChanged<int>? onQualityRankChanged;

  @override
  State<_LiveInsightsPanelHost> createState() => _LiveInsightsPanelHostState();
}

class _LiveInsightsPanelHostState extends State<_LiveInsightsPanelHost> {
  late LiveDataSaverSettings _settings = widget.settings;

  void _setSettings(LiveDataSaverSettings next) {
    if (!mounted) return;
    setState(() => _settings = next);
    widget.onDataSaverChanged?.call(next);
  }

  void _setQualityRank(int rank) {
    _setSettings(_settings.copyWith(mobileQualityRank: rank));
    widget.onQualityRankChanged?.call(rank);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.sampler,
    builder: (context, _) => Theme(
      data: Theme.of(context).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF6C8DFF),
          brightness: Brightness.dark,
        ),
      ),
      child: LiveInsightsPanel(
        state: widget.sampler.state,
        settings: _settings,
        qualityOptions: widget.qualityOptions,
        onSelectAudio: widget.onSelectAudio,
        onRestoreVideo: widget.onRestoreVideo,
        onDataSaverChanged: _setSettings,
        onQualityRankChanged: _setQualityRank,
      ),
    ),
  );
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
