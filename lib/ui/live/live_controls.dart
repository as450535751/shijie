import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../player/pictorial_playback.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/focus_ring.dart' show FocusRing;

const _shadow = [Shadow(color: Colors.black54, blurRadius: 5)];

class LiveControlBar extends StatelessWidget {
  const LiveControlBar({
    super.key,
    required this.top,
    required this.visible,
    required this.child,
  });

  final bool top;
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final edge = top ? Alignment.topCenter : Alignment.bottomCenter;
    final inset = MediaQuery.sizeOf(context).width >= 600 ? 20.0 : 8.0;
    final shade = DecoratedBox(
      decoration: BoxDecoration(
        gradient: OperationSkin.isPictorial(Theme.of(context))
            ? (top ? pictorialTopShade : pictorialBottomShade)
            : LinearGradient(
                begin: edge,
                end: -edge,
                colors: const [
                  Color(0xD9000000),
                  Color(0x90000000),
                  Colors.transparent,
                ],
                stops: const [0, .54, 1],
              ),
      ),
    );
    final controls = SafeArea(
      top: top,
      bottom: !top,
      child: Padding(
        padding: EdgeInsets.fromLTRB(inset, top ? 6 : 44, inset, top ? 40 : 12),
        child: Material(
          type: MaterialType.transparency,
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: child,
          ),
        ),
      ),
    );
    return Align(
      alignment: edge,
      child: ExcludeFocus(
        excluding: !visible,
        child: ExcludeSemantics(
          excluding: !visible,
          child: IgnorePointer(
            ignoring: !visible,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: Motion.of(context, Motion.short),
              child: Stack(
                children: [
                  Positioned.fill(child: IgnorePointer(child: shade)),
                  controls,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LiveControlButton extends StatelessWidget {
  const LiveControlButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.hint,
    this.focusNode,
    this.active = false,
    this.primary = false,
    this.size = 24,
    this.dimension = 48,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String? hint;
  final FocusNode? focusNode;
  final bool active;
  final bool primary;
  final double size;
  final double dimension;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final accent = theme.colorScheme.primary;
    final overlay = IsleTheme.overlayInk(theme);
    final primaryOverlay = overlay == null ? accent : Colors.black12;
    final control = SizedBox(
      width: AppScope.of(context).television
          ? math.max(52, dimension)
          : dimension,
      height: dimension,
      child: onLongPress != null
          ? Semantics(
              button: true,
              label: label,
              hint: hint,
              child: Tooltip(
                message: [label, ?hint].join(' · '),
                excludeFromSemantics: true,
                triggerMode: TooltipTriggerMode.manual,
                child: InkWell(
                  customBorder: pictorial
                      ? const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(
                            Radius.circular(PictorialTheme.controlRadius),
                          ),
                        )
                      : const CircleBorder(),
                  focusNode: focusNode,
                  focusColor: Colors.white30,
                  onTap: onTap,
                  onLongPress: onLongPress,
                  child: Icon(
                    icon,
                    size: size,
                    color: Colors.white,
                    shadows: _shadow,
                  ),
                ),
              ),
            )
          : IconButton(
              focusNode: focusNode,
              tooltip: label,
              isSelected: active ? true : null,
              onPressed: onTap,
              style: IconButton.styleFrom(
                padding: EdgeInsets.zero,
                backgroundColor: primary
                    ? (pictorial ? accent : Colors.white)
                    : Colors.transparent,
                foregroundColor: primary
                    ? (pictorial
                          ? theme.colorScheme.onPrimary
                          : const Color(0xFF101419))
                    : active
                    ? accent
                    : Colors.white,
                overlayColor: overlay,
                focusColor: primary ? primaryOverlay : Colors.white30,
                hoverColor: primary ? primaryOverlay : Colors.white12,
              ),
              icon: Icon(icon, size: size, shadows: primary ? null : _shadow),
            ),
    );
    return pictorial && onLongPress != null
        ? FocusRing(
            radius: PictorialTheme.controlRadius,
            scale: 1,
            offset: 0,
            child: control,
          )
        : control;
  }
}

class LiveTitle extends StatelessWidget {
  const LiveTitle({
    super.key,
    required this.title,
    required this.subtitle,
    required this.status,
    required this.statusColor,
    required this.recording,
    this.compact = false,
  });

  final String title;
  final String subtitle;
  final String status;
  final Color statusColor;
  final bool recording;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines:
              !compact &&
                  MediaQuery.orientationOf(context) == Orientation.portrait
              ? 2
              : 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 17,
            height: 1.24,
            fontWeight: FontWeight.w600,
            shadows: _shadow,
          ),
        ),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            children: [
              if (recording)
                const TextSpan(
                  text: '● REC   ',
                  style: TextStyle(
                    color: Color(0xFFFF7777),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              TextSpan(
                text: '●  $status',
                semanticsLabel: status,
                style: TextStyle(
                  color: statusColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (subtitle.isNotEmpty) TextSpan(text: '   $subtitle'),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 12,
            height: 1.25,
            color: Colors.white70,
            shadows: _shadow,
          ),
        ),
      ],
    );
    if (!compact || !OperationSkin.isPictorial(Theme.of(context))) {
      return content;
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: .92),
        borderRadius: BorderRadius.circular(PictorialTheme.controlRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: content,
      ),
    );
  }
}

class LivePlaybackControls extends StatelessWidget {
  const LivePlaybackControls({
    super.key,
    required this.playing,
    required this.muted,
    required this.onPlayPause,
    required this.onMute,
    required this.onSkip,
    required this.quality,
    required this.line,
    required this.chat,
    required this.fullscreen,
    this.returnLive,
  });

  final bool playing;
  final bool muted;
  final VoidCallback onPlayPause;
  final VoidCallback onMute;
  final ValueChanged<int>? onSkip;
  final LiveStreamLabel? quality;
  final LiveStreamLabel? line;
  final Widget? chat;
  final Widget? fullscreen;
  final Widget? returnLive;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final target = AppScope.of(context).television ? 52.0 : 48.0;
      final skip = onSkip;
      final buttons =
          2 +
          (skip == null ? 0 : 2) +
          (chat == null ? 0 : 1) +
          (returnLive == null ? 0 : 1) +
          (fullscreen == null ? 0 : 1);
      final qualityWidth = quality?.preferredWidth(context) ?? 0;
      final lineWidth = line?.preferredWidth(context) ?? 0;
      final wide =
          MediaQuery.orientationOf(context) == Orientation.landscape &&
          bounds.maxWidth >= 500 &&
          bounds.maxWidth >= buttons * target + qualityWidth + lineWidth + 8;
      final play = LiveControlButton(
        icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        label: playing ? tr('暂停') : tr('播放'),
        onTap: onPlayPause,
        primary: true,
        dimension: wide ? 48 : 56,
        size: wide ? 30 : 36,
      );
      final mute = LiveControlButton(
        icon: muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
        label: muted ? tr('取消静音') : tr('静音'),
        onTap: onMute,
      );
      final transport = [
        if (skip != null)
          LiveControlButton(
            icon: Icons.skip_previous_rounded,
            label: tr('上一台'),
            onTap: () => skip(-1),
            size: 30,
          ),
        play,
        if (skip != null)
          LiveControlButton(
            icon: Icons.skip_next_rounded,
            label: tr('下一台'),
            onTap: () => skip(1),
            size: 30,
          ),
      ];
      final selectors = Expanded(
        child: LayoutBuilder(
          builder: (context, space) {
            final available = space.maxWidth;
            final left = math.min(
              qualityWidth,
              math.max(available / 2, available - lineWidth),
            );
            return Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (quality != null) SizedBox(width: left, child: quality),
                if (line != null)
                  SizedBox(
                    width: math.min(lineWidth, available - left),
                    child: line,
                  ),
              ],
            );
          },
        ),
      );
      if (wide) {
        return Row(
          children: [
            ...transport,
            const SizedBox(width: 8),
            mute,
            ?chat,
            ?returnLive,
            selectors,
            ?fullscreen,
          ],
        );
      }
      final minimumWidth = 56 + target * (skip == null ? 2 : 4);
      final centered = Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          mute,
          ...transport,
          fullscreen ?? SizedBox(width: target),
        ],
      );
      return Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (chat != null ||
                  returnLive != null ||
                  quality != null ||
                  line != null) ...[
                Row(children: [?chat, ?returnLive, selectors]),
                const SizedBox(height: 4),
              ],
              if (bounds.maxWidth >= minimumWidth)
                centered
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(width: minimumWidth, child: centered),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class LiveStreamLabel extends StatelessWidget {
  const LiveStreamLabel(this.text, {super.key, this.menu, this.retry = false});

  final String text;
  final Widget Function(Widget child)? menu;
  final bool retry;
  static const _style = TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    shadows: _shadow,
  );

  double preferredWidth(BuildContext context) {
    final media = MediaQuery.of(context);
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style
            .merge(_style)
            .copyWith(
              fontWeight: media.boldText ? FontWeight.bold : null,
              letterSpacing: media.letterSpacingOverride,
              wordSpacing: media.wordSpacingOverride,
            ),
      ),
      maxLines: 1,
      textScaler: media.textScaler,
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final width = painter.width.ceilToDouble() + 16 + (menu == null ? 0 : 17);
    painter.dispose();
    return width.clamp(AppScope.of(context).television ? 52.0 : 48.0, 240.0);
  }

  @override
  Widget build(BuildContext context) {
    final selectable = menu != null;
    final label = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: 48,
        minWidth: AppScope.of(context).television ? 52 : 48,
        maxWidth: 240,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _style.copyWith(
                  color: selectable ? Colors.white : Colors.white70,
                ),
              ),
            ),
            if (selectable)
              Icon(
                retry
                    ? Icons.refresh_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 17,
                color: retry
                    ? Theme.of(context).colorScheme.primary
                    : Colors.white70,
                shadows: _shadow,
              ),
          ],
        ),
      ),
    );
    final control = menu?.call(label) ?? label;
    return selectable && OperationSkin.isPictorial(Theme.of(context))
        ? FocusRing(
            radius: PictorialTheme.controlRadius,
            scale: 1,
            offset: 0,
            child: control,
          )
        : control;
  }
}
