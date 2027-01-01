import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../playback_session.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/motion/motion_widgets.dart';
import 'playback_sheets.dart';

bool isIsleMobileTheme(BuildContext context) =>
    OperationSkin.isIsle(Theme.of(context));

ThemeData mobilePlayerTheme(BuildContext context) => playerTheme(context);

double mobileControlSize(BuildContext context, double requested) {
  final theme = Theme.of(context);
  final target = OperationSkin.isPictorial(theme)
      ? PictorialTheme.touchTarget.width
      : OperationSkin.isIsle(theme)
      ? IsleTheme.touchTarget.width
      : 0.0;
  return requested < target ? target : requested;
}

ButtonStyle mobileOverlayIconButtonStyle(
  BuildContext context, {
  required double size,
  Color? classicBackgroundColor,
  double classicRadius = 0,
}) {
  final isle = isIsleMobileTheme(context);
  final pictorial = OperationSkin.isPictorial(Theme.of(context));
  return IconButton.styleFrom(
    fixedSize: Size.square(mobileControlSize(context, size)),
    minimumSize: pictorial
        ? PictorialTheme.touchTarget
        : isle
        ? IsleTheme.touchTarget
        : null,
    tapTargetSize: isle || pictorial ? MaterialTapTargetSize.shrinkWrap : null,
    padding: EdgeInsets.zero,
    shape: pictorial
        ? null
        : isle
        ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))
        : classicRadius > 0
        ? RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(classicRadius),
          )
        : null,
    backgroundColor: isle || pictorial
        ? Colors.transparent
        : classicBackgroundColor,
    side: isle ? BorderSide.none : null,
    overlayColor: isle ? Colors.white.withValues(alpha: .12) : null,
  );
}

ButtonStyle mobileOverlayTextButtonStyle(
  BuildContext context, {
  required bool bold,
}) {
  final isle = isIsleMobileTheme(context);
  return TextButton.styleFrom(
    fixedSize: Size.fromHeight(mobileControlSize(context, 40)),
    minimumSize: isle ? const Size(50, 44) : null,
    padding: EdgeInsets.symmetric(horizontal: isle ? 10 : 12),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    foregroundColor: Colors.white,
    disabledForegroundColor: Colors.white.withValues(alpha: .6),
    backgroundColor: isle ? Colors.transparent : null,
    side: isle ? BorderSide.none : null,
    overlayColor: isle ? Colors.white.withValues(alpha: .12) : null,
    shape: isle
        ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))
        : null,
    textStyle: TextStyle(
      fontSize: 14,
      fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
    ),
  );
}

BoxDecoration mobileOverlayBadgeDecoration(
  BuildContext context, {
  double classicOpacity = .5,
  double radius = 12,
}) {
  final theme = Theme.of(context);
  final isle = OperationSkin.isIsle(theme);
  final colors = theme.colorScheme;
  if (OperationSkin.isPictorial(theme)) {
    return BoxDecoration(
      color: playerTheme(
        context,
      ).colorScheme.surfaceContainer.withValues(alpha: .96),
      borderRadius: BorderRadius.circular(PictorialTheme.controlRadius),
    );
  }
  return BoxDecoration(
    color: isle
        ? colors.surfaceContainerHigh.withValues(alpha: .96)
        : Colors.black.withValues(alpha: classicOpacity),
    borderRadius: BorderRadius.circular(isle ? IsleTheme.groupRadius : radius),
  );
}

Color mobileEpisodeSurface(BuildContext context) {
  final theme = Theme.of(context);
  if (OperationSkin.isPictorial(theme)) {
    return playerTheme(context).colorScheme.surfaceContainerHigh;
  }
  return OperationSkin.isIsle(theme)
      ? theme.colorScheme.surfaceContainerHigh
      : Colors.white.withValues(alpha: .14);
}

class MobileDanmakuButton extends StatelessWidget {
  const MobileDanmakuButton({
    super.key,
    required this.session,
    required this.onFailure,
    this.size = 40,
  });

  final PlaybackSession session;
  final VoidCallback onFailure;
  final double size;

  Future<void> _toggle() async {
    try {
      await session.toggleDanmaku();
    } catch (_) {
      onFailure();
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _button);

  Widget _button(BuildContext context, BoxConstraints constraints) {
    final slot = mobileControlSize(context, size);
    if (constraints.maxWidth < slot) return const SizedBox.shrink();
    final enabled = session.danmakuEnabled;
    final icon = enabled
        ? Icons.subtitles_rounded
        : Icons.subtitles_off_rounded;
    return Align(
      alignment: Alignment.centerRight,
      widthFactor: 1,
      child: Semantics(
        toggled: enabled,
        child: IconButton(
          onPressed: _toggle,
          tooltip: tr(enabled ? '关闭弹幕' : '打开弹幕'),
          icon: ToggleIconSwitcher(child: Icon(icon, key: ValueKey(icon))),
          color: enabled ? Theme.of(context).colorScheme.primary : Colors.white,
          style: mobileOverlayIconButtonStyle(context, size: size),
        ),
      ),
    );
  }
}

LinearGradient islePlayerShade({required bool top}) => LinearGradient(
  begin: top ? Alignment.topCenter : Alignment.bottomCenter,
  end: top ? Alignment.bottomCenter : Alignment.topCenter,
  stops: const [0, .55, 1],
  colors: [
    Color(top ? 0xED101014 : 0xF70A0A0D),
    Color(top ? 0x98101014 : 0xB00A0A0D),
    const Color(0x000A0A0D),
  ],
);

class IsleTimeTrack extends StatelessWidget {
  const IsleTimeTrack({
    super.key,
    required this.current,
    required this.total,
    required this.dragging,
    required this.slider,
  });
  final String current;
  final String total;
  final bool dragging;
  final Widget slider;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
      color: Color(0xFFEEEEEE),
      fontSize: 13,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final limit = (constraints.maxWidth * .26).clamp(0.0, 110.0);
        Widget clock(String value, bool active) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: limit),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: active
                  ? style.copyWith(color: Theme.of(context).colorScheme.primary)
                  : style,
            ),
          ),
        );
        return Row(
          spacing: 10,
          children: [
            clock(current, dragging),
            Expanded(child: SizedBox(height: 44, child: slider)),
            clock(total, false),
          ],
        );
      },
    );
  }
}
