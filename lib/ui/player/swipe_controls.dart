import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../../playback_session.dart';
import 'fade_presence.dart';
import 'player_surface.dart';

enum _Level { brightness, volume }

class SwipeControls extends StatefulWidget {
  const SwipeControls({
    super.key,
    required this.session,
    this.enabled = true,
    this.levels = false,
    this.episodes = false,
    this.mouseEpisodes = false,
    required this.child,
  });
  final PlaybackSession session;
  final bool enabled;
  final bool levels;
  final bool episodes;
  final bool mouseEpisodes;
  final Widget child;

  @override
  State<SwipeControls> createState() => _SwipeControlsState();
}

class _SwipeControlsState extends State<SwipeControls> {
  int? _lastHapticStep;
  int? _seekFrom;
  double _seekOffset = 0;
  _Level? _level;
  double? _value;
  double _pending = 0;
  double? _episodeOffset;
  Size? _lastSize;
  PlaybackSession get _session => widget.session;

  @override
  void didUpdateWidget(SwipeControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _seekCancel();
      _levelEnd();
      _episodeCancel();
    } else if (oldWidget.episodes != widget.episodes ||
        oldWidget.mouseEpisodes != widget.mouseEpisodes ||
        oldWidget.levels != widget.levels) {
      _levelEnd();
      _episodeCancel();
    }
  }

  int get _duration => _session.player.state.duration.inMilliseconds;

  int get _seekTarget => (_seekFrom! + _seekOffset).round().clamp(0, _duration);

  void _seekStart(DragStartDetails _) {
    if (!_session.ready || _duration <= 0) return;
    setState(() {
      _seekFrom = _session.player.state.position.inMilliseconds;
      _seekOffset = 0;
    });
  }

  void _seekUpdate(DragUpdateDetails details) {
    final from = _seekFrom;
    // context.size 在 widget 已卸载时是 null，用 ! 解包会直接崩。
    final size = context.size;
    if (from == null || size == null || size.width <= 0) return;
    final preferences = _session.store.playbackPreferences;
    final span = preferences.swipeSeekSpan;
    final offset = _seekOffset + details.delta.dx / size.width * span;
    final clamped = offset.clamp(-from, _duration - from).toDouble();
    setState(() => _seekOffset = clamped);

    if (preferences.swipeSeekHaptic) {
      // 每跨过一个刻度轻震一下，每屏约 12 下；按档位自适应，越滑越密。
      final target = (from + clamped).round().clamp(0, _duration);
      final step = (span / 12).round().clamp(1, 1 << 30);
      final hapticStep = (target / step).round();
      if (_lastHapticStep == null || hapticStep != _lastHapticStep) {
        _lastHapticStep = hapticStep;
        unawaited(HapticFeedback.selectionClick());
      }
    }
  }

  void _seekEnd(DragEndDetails _) {
    if (_seekFrom == null) return;
    final target = _seekTarget;
    setState(() {
      _seekFrom = null;
      _lastHapticStep = null;
    });
    unawaited(_session.seekTo(Duration(milliseconds: target)));
  }

  void _seekCancel() {
    if (_seekFrom != null) {
      setState(() {
        _seekFrom = null;
        _lastHapticStep = null;
      });
    }
  }

  Future<void> _levelStart(DragStartDetails details) async {
    final size = context.size;
    if (size == null || size.width <= 0 || size.height <= 0) return;
    final level = details.localPosition.dx < size.width / 2
        ? _Level.brightness
        : _Level.volume;
    setState(() {
      _level = level;
      _value = null;
      _pending = 0;
    });
    final value = await (level == _Level.brightness
        ? AppDevice.brightness()
        : AppDevice.volume());
    if (!mounted || _level != level || _value != null) return;
    if (value == null) return setState(() => _level = null);
    _apply(value + _pending);
  }

  void _levelUpdate(DragUpdateDetails details) {
    final size = context.size;
    if (_level == null || size == null || size.height <= 0) return;
    final delta = -details.delta.dy / size.height;
    if (_value case final value?) {
      _apply(value + delta);
    } else {
      _pending += delta;
    }
  }

  void _apply(double value) {
    final next = value.clamp(0.0, 1.0);
    setState(() => _value = next);
    unawaited(
      _level == _Level.brightness
          ? AppDevice.setBrightness(next)
          : AppDevice.setVolume(next),
    );
  }

  void _levelEnd() {
    if (_level != null) setState(() => _level = null);
  }

  int get _episodeStep {
    final offset = _episodeOffset ?? 0;
    final threshold = _switchDistance;
    if (offset.abs() < threshold) return 0;
    return offset < 0 ? 1 : -1;
  }

  double get _switchDistance => widget.mouseEpisodes
      ? 80
      : ((_lastSize?.height ?? 600) / 2).clamp(120.0, double.infinity);

  void _episodeStart(DragStartDetails _) {
    _lastSize = context.size;
    setState(() => _episodeOffset = 0);
  }

  void _episodeUpdate(DragUpdateDetails details) {
    final offset = _episodeOffset;
    if (offset == null) return;
    setState(() => _episodeOffset = offset + details.delta.dy);
  }

  void _episodeEnd(DragEndDetails details) {
    var step = _episodeStep;
    if (step == 0) {
      final offset = _episodeOffset ?? 0;
      final velocity = details.velocity.pixelsPerSecond.dy;
      if (offset < 0 && velocity < -700) {
        step = 1;
      } else if (offset > 0 && velocity > 700) {
        step = -1;
      }
    }
    _episodeCancel();
    if (step != 0) {
      unawaited(step > 0 ? _session.next() : _session.previous());
    }
  }

  void _episodeCancel() {
    if (_episodeOffset != null) setState(() => _episodeOffset = null);
  }

  String? _episodeLabel() => switch (_episodeStep) {
    1 => _session.hasNext ? tr('松手播放下一集') : tr('已经是最后一集'),
    -1 => _session.hasPrevious ? tr('松手播放上一集') : tr('已经是第一集'),
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final seek =
        widget.enabled &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final levels = seek && widget.levels;
    final mouseEpisodes = widget.enabled && widget.mouseEpisodes;
    final switchItems = widget.episodes && (mouseEpisodes || seek && !levels);
    final episodeLabel = _episodeLabel();
    final level = _level;
    final value = _value;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          supportedDevices: mouseEpisodes
              ? const {PointerDeviceKind.mouse}
              : null,
          onHorizontalDragStart: seek ? _seekStart : null,
          onHorizontalDragUpdate: seek ? _seekUpdate : null,
          onHorizontalDragEnd: seek ? _seekEnd : null,
          onHorizontalDragCancel: seek ? _seekCancel : null,
          onVerticalDragStart: levels
              ? (details) => unawaited(_levelStart(details))
              : switchItems
              ? _episodeStart
              : null,
          onVerticalDragUpdate: levels
              ? _levelUpdate
              : switchItems
              ? _episodeUpdate
              : null,
          onVerticalDragEnd: levels
              ? (_) => _levelEnd()
              : switchItems
              ? _episodeEnd
              : null,
          onVerticalDragCancel: levels
              ? _levelEnd
              : switchItems
              ? _episodeCancel
              : null,
          child: widget.child,
        ),
        FadePresence(
          child: _seekFrom != null
              ? _badge(_seekLabel())
              : level != null && value != null
              ? _badge(_levelBar(level, value))
              : episodeLabel != null
              ? _badge(
                  Text(
                    episodeLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                )
              : null,
        ),
      ],
    );
  }

  Widget _badge(Widget child) => IgnorePointer(
    child: Align(
      alignment: const Alignment(0, -.4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .5),
          borderRadius: BorderRadius.circular(12),
        ),
        child: child,
      ),
    ),
  );

  Widget _seekLabel() => Text.rich(
    TextSpan(
      text: formatClock(Duration(milliseconds: _seekTarget)),
      children: [
        TextSpan(
          text: ' / ${formatClock(_session.player.state.duration)}',
          style: TextStyle(color: Colors.white.withValues(alpha: .6)),
        ),
      ],
    ),
    style: const TextStyle(
      color: Colors.white,
      fontSize: 22,
      fontWeight: FontWeight.w700,
      fontFeatures: [FontFeature.tabularFigures()],
    ),
  );

  Widget _levelBar(_Level level, double value) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 10,
    children: [
      Icon(
        level == _Level.brightness
            ? Icons.brightness_6_rounded
            : value == 0
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        size: 22,
        color: Colors.white,
      ),
      SizedBox(
        width: 120,
        child: LinearProgressIndicator(
          value: value,
          minHeight: 4,
          borderRadius: BorderRadius.circular(2),
          color: Colors.white,
          backgroundColor: Colors.white.withValues(alpha: .25),
        ),
      ),
    ],
  );
}
