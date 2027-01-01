import 'live_adaptive_models.dart';

class LiveAdaptiveBufferPolicy {
  const LiveAdaptiveBufferPolicy({
    required this.startupBuffer,
    required this.cacheDuration,
    required this.rebufferTimeout,
    required this.startupTimeout,
    required this.demuxerMaxBytes,
  });

  final Duration startupBuffer;
  final Duration cacheDuration;
  final Duration rebufferTimeout;
  final Duration startupTimeout;
  final int demuxerMaxBytes;

  static LiveAdaptiveBufferPolicy forMode(LiveAdaptiveMode mode) =>
      switch (mode) {
        LiveAdaptiveMode.fastest => const LiveAdaptiveBufferPolicy(
          startupBuffer: Duration(milliseconds: 500),
          cacheDuration: Duration(seconds: 1),
          rebufferTimeout: Duration(seconds: 10),
          startupTimeout: Duration(seconds: 8),
          demuxerMaxBytes: 8 * 1024 * 1024,
        ),
        LiveAdaptiveMode.balanced => const LiveAdaptiveBufferPolicy(
          startupBuffer: Duration(seconds: 2),
          cacheDuration: Duration(seconds: 4),
          rebufferTimeout: Duration(seconds: 20),
          startupTimeout: Duration(seconds: 12),
          demuxerMaxBytes: 32 * 1024 * 1024,
        ),
        LiveAdaptiveMode.stable => const LiveAdaptiveBufferPolicy(
          startupBuffer: Duration(seconds: 6),
          cacheDuration: Duration(seconds: 12),
          rebufferTimeout: Duration(seconds: 35),
          startupTimeout: Duration(seconds: 20),
          demuxerMaxBytes: 64 * 1024 * 1024,
        ),
      };

  Map<String, String> get playerProperties => {
    'cache': 'yes',
    'cache-secs': '${cacheDuration.inMilliseconds / 1000}',
    'cache-pause': 'yes',
    'demuxer-max-bytes': '$demuxerMaxBytes',
  };
}

class LiveAdaptivePolicy {
  const LiveAdaptivePolicy(this.settings);

  final LiveAdaptiveSettings settings;

  LiveAdaptiveBufferPolicy get buffer =>
      LiveAdaptiveBufferPolicy.forMode(settings.mode);

  List<LiveAdaptiveMenuOption> get menu => [
    LiveAdaptiveMenuOption(
      action: LiveAdaptiveMenuAction.fastest,
      labelKey: '极速',
      selected: settings.mode == LiveAdaptiveMode.fastest,
      enabled: true,
    ),
    LiveAdaptiveMenuOption(
      action: LiveAdaptiveMenuAction.balanced,
      labelKey: '均衡',
      selected: settings.mode == LiveAdaptiveMode.balanced,
      enabled: true,
    ),
    LiveAdaptiveMenuOption(
      action: LiveAdaptiveMenuAction.stable,
      labelKey: '稳定',
      selected: settings.mode == LiveAdaptiveMode.stable,
      enabled: true,
    ),
    LiveAdaptiveMenuOption(
      action: LiveAdaptiveMenuAction.pinCurrentLine,
      labelKey: '固定当前线路',
      selected: settings.pinnedLineKey != null,
      enabled: true,
    ),
    LiveAdaptiveMenuOption(
      action: LiveAdaptiveMenuAction.restoreAutomaticLine,
      labelKey: '恢复自动选线',
      selected: settings.pinnedLineKey == null,
      enabled: settings.pinnedLineKey != null,
    ),
    LiveAdaptiveMenuOption(
      action: LiveAdaptiveMenuAction.probeLines,
      labelKey: '测速线路',
      selected: false,
      enabled: true,
    ),
  ];
}
