import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../widgets/motion/motion_widgets.dart';

class PlayerLockButton extends StatelessWidget {
  const PlayerLockButton({
    super.key,
    required this.locked,
    required this.onPressed,
    this.size = 44,
  });
  final bool locked;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final label = locked ? tr('解锁') : tr('锁定');
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final colors = theme.colorScheme;
    return Semantics(
      label: label,
      button: true,
      onTap: onPressed,
      excludeSemantics: true,
      child: IconButton(
        onPressed: onPressed,
        icon: ToggleIconSwitcher(
          child: Icon(
            locked ? Icons.lock_rounded : Icons.lock_open_rounded,
            key: ValueKey(locked),
            shadows: const [Shadow(color: Colors.black87, blurRadius: 8)],
          ),
        ),
        iconSize: 22,
        color: (isle || OperationSkin.isPictorial(theme)) && locked
            ? colors.primary
            : Colors.white,
        tooltip: label,
        style: IconButton.styleFrom(
          fixedSize: Size.square(size),
          backgroundColor: isle ? Colors.transparent : null,
          side: isle ? BorderSide.none : null,
          padding: EdgeInsets.zero,
          shape: OperationSkin.isPictorial(theme) ? null : const CircleBorder(),
        ),
      ),
    );
  }
}

class BoostUnlockButton extends StatelessWidget {
  const BoostUnlockButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final colors = theme.colorScheme;
    return TextButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.lock_open_rounded, size: 18),
      label: Text(tr('取消倍速锁定')),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 44),
        foregroundColor: isle ? colors.onSurface : Colors.white,
        backgroundColor: isle ? colors.surfaceContainerHigh : Colors.black87,
        shape: OperationSkin.isPictorial(theme) ? null : const StadiumBorder(),
      ),
    );
  }
}

class PlayerLockOverlay extends StatefulWidget {
  const PlayerLockOverlay({
    super.key,
    required this.locked,
    required this.onUnlock,
    required this.onBlocked,
    required this.alignments,
    this.padding = EdgeInsets.zero,
  });
  final bool locked;
  final VoidCallback onUnlock;
  final VoidCallback onBlocked;
  final List<AlignmentGeometry> alignments;
  final EdgeInsetsGeometry padding;

  @override
  State<PlayerLockOverlay> createState() => _PlayerLockOverlayState();
}

class _PlayerLockOverlayState extends State<PlayerLockOverlay> {
  static const _visibleFor = Duration(seconds: 3);
  Timer? _hideTimer;
  bool _shown = true;

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void didUpdateWidget(PlayerLockOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.locked == oldWidget.locked) return;
    if (!widget.locked) {
      _hideTimer?.cancel();
      _hideTimer = null;
      return;
    }
    _shown = true;
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_visibleFor, () {
      if (!mounted || !widget.locked) return;
      setState(() => _shown = false);
    });
  }

  void _tap() {
    if (!_shown) {
      setState(() => _shown = true);
    } else {
      widget.onBlocked();
    }
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.locked) return const SizedBox.shrink();
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(behavior: HitTestBehavior.opaque, onTap: _tap),
        Padding(
          padding: widget.padding,
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (final alignment in widget.alignments)
                Align(
                  alignment: alignment,
                  child: IgnorePointer(
                    ignoring: !_shown,
                    child: AnimatedOpacity(
                      opacity: _shown ? 1 : 0,
                      duration: Motion.of(
                        context,
                        const Duration(milliseconds: 220),
                      ),
                      curve: Curves.easeOut,
                      child: ExcludeFocus(
                        excluding: !_shown,
                        child: PlayerLockButton(
                          locked: true,
                          onPressed: widget.onUnlock,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
