import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/motion.dart';
import 'cover_image.dart';
import 'focus_ring.dart';
import 'motion/motion_widgets.dart';

const _coverRadius = 12.0;

/// 默认封面比例（竖版海报）。
const defaultCoverAspect = 2 / 3;

/// 列表布局用的宽图比例。
const listCoverAspect = 16 / 9;

/// 瀑布流用的比例：比海报宽，但仍偏竖，能装下宽图。
const waterfallCoverAspect = 3 / 4;

class _PosterButton extends StatefulWidget {
  const _PosterButton({
    required this.cover,
    required this.caption,
    required this.label,
    required this.onTap,
    this.onMore,
    this.allowMouseMore = true,
    this.focusNode,
    this.autofocus = false,
    this.checked,
    this.coverAspect = defaultCoverAspect,
    this.radius = _coverRadius,
  });
  final Widget cover;

  /// 封面圆角；网格模式用更小的值以显紧凑。
  final double radius;

  /// 封面宽高比；不同布局用不同比例。
  final double coverAspect;
  final List<Widget> caption;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final bool allowMouseMore;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? checked;

  @override
  State<_PosterButton> createState() => _PosterButtonState();
}

class _PosterButtonState extends State<_PosterButton> {
  bool _focused = false;
  bool _hovered = false;
  bool _pressed = false;
  bool _mouseDown = false;

  @override
  Widget build(BuildContext context) {
    final visible = focusVisible(_focused);
    final layer = _pressed ? 0.12 : (_hovered ? 0.08 : 0.0);
    final button = InkWell(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onTap: widget.onTap,
      onTapDown: (details) =>
          _mouseDown = details.kind == PointerDeviceKind.mouse,
      onLongPress: widget.onMore == null
          ? null
          : () {
              if (!_mouseDown || widget.allowMouseMore) widget.onMore?.call();
            },
      onSecondaryTap: widget.allowMouseMore ? widget.onMore : null,
      onFocusChange: (focused) => setState(() => _focused = focused),
      onHover: (hovered) => setState(() => _hovered = hovered),
      onHighlightChanged: (pressed) => setState(() => _pressed = pressed),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      splashFactory: NoSplash.splashFactory,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: widget.coverAspect,
            child: FocusOutline(
              visible: visible,
              radius: widget.radius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  widget.cover,
                  IgnorePointer(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(widget.radius),
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: layer),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          ...widget.caption,
        ],
      ),
    );
    return Semantics(
      label: widget.label,
      checked: widget.checked,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): ?widget.onMore,
        },
        child: AnimatedScale(
          scale: visible && AppScope.of(context).television ? 1.06 : 1,
          duration: const Duration(milliseconds: 120),
          child: button,
        ),
      ),
    );
  }
}

Widget _line(BuildContext context, String text, TextStyle style, int lines) =>
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        height:
            MediaQuery.textScalerOf(context).scale(style.fontSize!) *
            style.height! *
            lines,
        child: Text(
          text,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    );

class DramaTile extends StatelessWidget {
  const DramaTile({
    super.key,
    required this.drama,
    required this.onTap,
    this.subtitle,
    this.rank,
    this.onMore,
    this.focusNode,
    this.autofocus = false,
    this.showScore = false,
    this.exploreBlur = false,
    this.watched = false,
    this.coverAspect = defaultCoverAspect,
    this.titleLines = 2,
    this.showSubtitle = true,
    this.radius = _coverRadius,
  });
  final Drama drama;

  /// 封面宽高比。网格用 2:3，瀑布流用 3:4，列表用 16:9。
  final double coverAspect;

  /// 标题最多几行；瀑布流按 3 行算高度差。
  final int titleLines;

  /// 是否显示副标题（分类）。瀑布流空间紧张时可以关掉。
  final bool showSubtitle;

  /// 封面圆角。
  final double radius;
  final VoidCallback onTap;
  final bool showScore;
  final bool exploreBlur;
  final bool watched;
  final String? subtitle;
  final int? rank;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final bool autofocus;

  static TextStyle titleStyle(BuildContext context, {bool watched = false}) =>
      TextStyle(
        fontSize: AppScope.of(context).television ? 15 : 14,
        fontWeight: watched ? FontWeight.w400 : FontWeight.w600,
        height: 1.3,
        color: watched ? Theme.of(context).colorScheme.onSurfaceVariant : null,
      );

  static TextStyle subtitleStyle(BuildContext context) => TextStyle(
    fontSize: AppScope.of(context).television ? 13 : 12,
    height: 1.3,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  );

  /// 卡片总高度：封面按比例算，加上标题与副标题的行高。
  static double extentFor(
    BuildContext context,
    double width, {
    double coverAspect = defaultCoverAspect,
    int titleLines = 2,
    bool showSubtitle = true,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final title =
        scaler.scale(titleStyle(context).fontSize!) * 1.3 * titleLines;
    final subtitle = showSubtitle
        ? 2 + scaler.scale(subtitleStyle(context).fontSize!) * 1.3
        : 0.0;
    return (width / coverAspect + 4 + title + subtitle).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) => _PosterButton(
    coverAspect: coverAspect,
    radius: radius,
    cover: DramaCover(
      drama: drama,
      radius: radius,
      rank: rank,
      showScore: showScore,
      exploreBlur: exploreBlur,
      thumbnail: exploreBlur,
    ),
    label: [
      if (rank != null) tr('第{0}名', [rank]),
      drama.title,
      if (watched) tr('已看过'),
      tr('{0}集', [drama.episodes]),
      if (drama.vip) 'VIP',
      if (showScore && drama.score.isNotEmpty) tr('评分{0}', [drama.score]),
    ].join(tr('，')),
    onTap: onTap,
    onMore: onMore,
    allowMouseMore: !desktopPlatform,
    focusNode: focusNode,
    autofocus: autofocus,
    caption: [
      const SizedBox(height: 4),
      _line(
        context,
        drama.title,
        titleStyle(context, watched: watched),
        titleLines,
      ),
      if (showSubtitle) ...[
        const SizedBox(height: 2),
        _line(
          context,
          subtitle ?? drama.subtitleLabel,
          subtitleStyle(context),
          1,
        ),
      ],
    ],
  );
}

class ProgressPoster extends StatelessWidget {
  const ProgressPoster({
    super.key,
    required this.drama,
    required this.progress,
    required this.caption,
    this.overlayCaption,
    required this.onTap,
    this.tag,
    this.onMore,
    this.focusNode,
    this.width = 100,
    this.selected,
    this.badge,
    this.coverAspect = defaultCoverAspect,
  });
  final Drama drama;
  final double? progress;
  final String caption;
  final String? overlayCaption;
  final String? tag;
  final String? badge;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final double width;
  final bool? selected;
  final double coverAspect;

  static double extentFor(
    BuildContext context,
    double width, {
    bool overlayCaption = false,
    double coverAspect = defaultCoverAspect,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final television = AppScope.of(context).television;
    final title = scaler.scale(television ? 15 : 14) * 1.3;
    final caption = scaler.scale(television ? 13 : 12) * 1.3;
    return (width / coverAspect +
            8 +
            title +
            (overlayCaption ? 0 : 2 + caption))
        .ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final television = AppScope.of(context).television;
    final overlay = overlayCaption;
    return SizedBox(
      width: width,
      child: _PosterButton(
        coverAspect: coverAspect,
        cover: Stack(
          fit: StackFit.expand,
          children: [
            DramaCover(drama: drama, radius: _coverRadius, details: false),
            if (tag case final tag?)
              Positioned(
                left: 8,
                right: 8,
                top: 8,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.58),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                  ),
                ),
              ),
            if (badge case final badge? when selected == null)
              Positioned(
                right: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: colors.onPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            if (television)
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.all(
                      Radius.circular(_coverRadius),
                    ),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [.55, 1],
                      colors: [Colors.transparent, Color(0xB3000000)],
                    ),
                  ),
                ),
              ),
            if (overlay != null && overlay.isNotEmpty) ...[
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    height: television ? 64 : (coverAspect > 1 ? 40 : 54),
                    decoration: BoxDecoration(
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(_coverRadius),
                      ),
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.78),
                          Colors.black.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 8,
                right: 8,
                bottom: television ? 16 : 9,
                child: IgnorePointer(
                  child: Text(
                    overlay,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                      shadows: [
                        Shadow(
                          color: Colors.black54,
                          blurRadius: 4,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
            if (progress case final progress?)
              Positioned(
                left: television ? 8 : _coverRadius,
                right: television ? 8 : _coverRadius,
                bottom: television ? 8 : 0,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(television ? 2 : 1.5),
                  child: LinearProgressIndicator(
                    value: progress.clamp(0.0, 1.0),
                    minHeight: television ? 4 : 3,
                    color: colors.primaryFixedDim,
                    backgroundColor: Colors.white.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.zero,
                    stopIndicatorColor: Colors.transparent,
                  ),
                ),
              ),
            if (selected case final selected?) ...[
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: selected ? 1 : 0,
                  duration: Motion.of(context, Motion.short),
                  curve: Motion.standard,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(_coverRadius),
                      border: Border.all(color: colors.primary, width: 3),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 8,
                top: 8,
                child: AnimatedContainer(
                  duration: Motion.of(context, Motion.short),
                  curve: Motion.standard,
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? colors.primary
                        : Colors.black.withValues(alpha: 0.35),
                    border: selected
                        ? null
                        : Border.all(color: Colors.white, width: 2),
                  ),
                  child: ToggleIconSwitcher(
                    child: selected
                        ? Icon(
                            Icons.check_rounded,
                            key: const ValueKey(true),
                            size: 18,
                            color: colors.onPrimary,
                          )
                        : const SizedBox.shrink(key: ValueKey(false)),
                  ),
                ),
              ),
            ],
          ],
        ),
        label: [drama.title, ?tag, ?badge, caption].join(tr('，')),
        checked: selected,
        onTap: onTap,
        onMore: onMore,
        focusNode: focusNode,
        caption: [
          const SizedBox(height: 8),
          _line(
            context,
            drama.title,
            TextStyle(
              fontSize: television ? 15 : 14,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
            1,
          ),
          if (overlay == null || overlay.isEmpty) ...[
            const SizedBox(height: 2),
            _line(
              context,
              caption,
              TextStyle(
                fontSize: television ? 13 : 12,
                height: 1.3,
                color: colors.onSurfaceVariant,
              ),
              1,
            ),
          ],
        ],
      ),
    );
  }
}
