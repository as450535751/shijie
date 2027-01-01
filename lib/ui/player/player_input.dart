import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../desktop_player_bindings.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';

class PlayerPointerClaim {
  static PointerEvent? _handled;

  static void claim(PointerDownEvent event) =>
      _handled = event.original ?? event;

  static bool isClaimed(PointerDownEvent event) =>
      identical(_handled, event.original ?? event);
}

class PlayerKeyClaim {
  static final _handled = Expando<bool>();

  static void claim(KeyEvent event) => _handled[event] = true;

  static bool isClaimed(KeyEvent event) => _handled[event] == true;
}

class PlayerInputController {
  PlayerInputController({
    required this.session,
    required this.scope,
    this.onFullscreen,
    this.onHint,
    this._seekStep,
  });
  final PlaybackSession Function() session;
  final PlayerInputScope scope;
  final VoidCallback? onFullscreen;
  final ValueChanged<String>? onHint;
  final int? _seekStep;
  int get seekStep =>
      _seekStep ??
      (defaultTargetPlatform == TargetPlatform.windows
          ? session().preferences.seekStep
          : 5);
  final _wheelClock = Stopwatch()..start();
  Duration? _lastWheelEpisode;

  bool _acceptEpisodeWheel() {
    final now = _wheelClock.elapsed;
    final previous = _lastWheelEpisode;
    _lastWheelEpisode = now;
    return !session().loading &&
        (previous == null ||
            now - previous >= const Duration(milliseconds: 700));
  }

  DesktopPlayerBindings get bindings => desktopPlatform
      ? session().preferences.desktopBindings
      : const DesktopPlayerBindings();

  void invoke(PlayerInputAction action) {
    final playback = session();
    if (playback.locked) {
      if (action == PlayerInputAction.fullscreen) onFullscreen?.call();
      return;
    }
    switch (action) {
      case PlayerInputAction.playPause:
        playback.togglePlayback();
      case PlayerInputAction.nextEpisode || PlayerInputAction.previousEpisode:
        if (playback.loading) return;
        final direction = action == PlayerInputAction.nextEpisode ? 1 : -1;
        final index = playback.index + direction;
        if (index < 0 || index >= playback.detail.episodes.length) {
          onHint?.call(index < 0 ? tr('已经是第一集') : tr('已经是最后一集'));
          return;
        }
        unawaited(playback.play(index));
        onHint?.call(tr('第 {0} 集', [playback.detail.episodes[index].number]));
      case PlayerInputAction.seekForward || PlayerInputAction.seekBackward:
        final seconds = action == PlayerInputAction.seekForward
            ? seekStep
            : -seekStep;
        if (playback.seekBy(seconds) != null) {
          onHint?.call(
            tr('{0} {1} 秒', [seconds > 0 ? tr('快进') : tr('快退'), seconds.abs()]),
          );
        }
      case PlayerInputAction.volumeUp || PlayerInputAction.volumeDown:
        final volume = playback.changeVolume(
          action == PlayerInputAction.volumeUp ? 5 : -5,
        );
        onHint?.call(volume == 0 ? tr('已静音') : tr('音量 {0}%', [volume.round()]));
      case PlayerInputAction.mute:
        unawaited(playback.toggleMute());
        onHint?.call(tr('已切换静音'));
      case PlayerInputAction.fullscreen:
        onFullscreen?.call();
    }
  }

  bool wheel(
    PointerSignalEvent event,
    BuildContext context, {
    bool volumeOnly = false,
  }) {
    if (!desktopPlatform ||
        event is! PointerScrollEvent ||
        event.scrollDelta.dy == 0) {
      return false;
    }
    final up = event.scrollDelta.dy < 0;
    final action = volumeOnly
        ? (up ? PlayerInputAction.volumeUp : PlayerInputAction.volumeDown)
        : bindings.resolveWheel(up, scope);
    if (action == null) return false;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!context.mounted ||
          ModalRoute.of(context)?.isCurrent == false ||
          session().locked) {
        return;
      }
      if (!action.episode || _acceptEpisodeWheel()) invoke(action);
    });
    return true;
  }

  bool pointerDown(PointerDownEvent event, BuildContext context) {
    if (!desktopPlatform || PlayerPointerClaim.isClaimed(event)) return false;
    final input = PlayerPointerInput.fromButtons(event.buttons);
    if (input == null) return false;
    final action = bindings.resolvePointer(input, scope);
    if (action == null) return false;
    if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
      return false;
    }
    PlayerPointerClaim.claim(event);
    invoke(action);
    return true;
  }
}

class DesktopPlayerShortcuts extends StatefulWidget {
  const DesktopPlayerShortcuts({
    super.key,
    required this.controller,
    this.repeatSeek = true,
    required this.child,
  });
  final PlayerInputController controller;
  final bool repeatSeek;
  final Widget child;

  @override
  State<DesktopPlayerShortcuts> createState() => _DesktopPlayerShortcutsState();
}

class _DesktopPlayerShortcutsState extends State<DesktopPlayerShortcuts> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (!mounted ||
        !desktopPlatform ||
        PlayerKeyClaim.isClaimed(event) ||
        PictureInPicture.instance.shown ||
        ModalRoute.of(context)?.isCurrent == false ||
        keyboardControlsFocused(event) ||
        focusedTextField() != null) {
      return false;
    }
    final action = widget.controller.bindings.resolveKey(
      event,
      widget.controller.scope,
    );
    if (action == null) return false;
    final down = event is KeyDownEvent;
    final repeat =
        action.repeats ||
        widget.repeatSeek &&
            (action == PlayerInputAction.seekForward ||
                action == PlayerInputAction.seekBackward);
    if (down || repeat && event is KeyRepeatEvent) {
      widget.controller.invoke(action);
    }
    PlayerKeyClaim.claim(event);
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class PlayerPointerRegion extends StatelessWidget {
  const PlayerPointerRegion({
    super.key,
    required this.controller,
    this.wheel = true,
    this.enabled = true,
    this.volumeWheel = false,
    required this.child,
  });
  final PlayerInputController controller;
  final bool wheel;
  final bool enabled;
  final bool volumeWheel;
  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerSignal: enabled && wheel
        ? (event) => controller.wheel(event, context, volumeOnly: volumeWheel)
        : null,
    onPointerDown: enabled
        ? (event) => controller.pointerDown(event, context)
        : null,
    child: child,
  );
}
