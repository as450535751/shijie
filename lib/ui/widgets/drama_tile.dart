import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import 'cover_image.dart';
import 'focus_ring.dart';
import 'library_layout.dart';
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

class _PosterButtonState extends State<_PosterButton> with FocusHighlightState {
  bool _hovered = false;
  bool _pressed = false;
  bool _mouseDown = false;

  @override
  Widget build(BuildContext context) {
    final visible = showFocus;
    final theme = Theme.of(context);
    final compact =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    final radius = DramaCover.radiusFor(theme, widget.radius);
    final television = AppScope.of(context).television;
    final duration = compact
        ? Motion.of(context, Motion.short)
        : const Duration(milliseconds: 120);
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
      onFocusChange: updateFocus,
      onHover: (hovered) => setState(() => _hovered = hovered),
      onHighlightChanged: (pressed) => setState(() => _pressed = pressed),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      splashFactory: NoSplash.splashFactory,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: DramaTile.minimumCoverHeight(context),
            ),
            child: AspectRatio(
              aspectRatio: widget.coverAspect,
              child: FocusOutline(
                visible: visible,
                radius: radius,
                offset: compact ? 1 : 3,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    widget.cover,
                    IgnorePointer(
                      child: AnimatedContainer(
                        duration: duration,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(radius),
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: layer,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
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
      button: compact ? true : null,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): ?widget.onMore,
        },
        child: television
            ? AnimatedScale(
                scale: visible ? (compact ? 1.03 : 1.06) : 1,
                duration: duration,
                child: button,
              )
            : button,
      ),
    );
  }
}

const _lineInset = 2.0;

Widget _line(
  BuildContext context,
  String text,
  TextStyle style,
  int lines, {
  bool fixedHeight = true,
}) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: _lineInset),
  child: SizedBox(
    height: fixedHeight
        ? MediaQuery.textScalerOf(context).scale(style.fontSize!) *
              style.height! *
              lines
        : null,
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
    this.badgeText,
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

  /// 标题最多几行；0 表示隐藏。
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
  final String? badgeText;
  final int? rank;
  final VoidCallback? onMore;
  final FocusNode? focusNode;
  final bool autofocus;

  static TextStyle titleStyle(BuildContext context, {bool watched = false}) {
    final theme = Theme.of(context);
    final library = LibraryLayout.adaptive(context);
    return TextStyle(
      fontSize: AppScope.of(context).television
          ? (library ? 16 : 15)
          : (library ? 15 : 14),
      fontWeight: watched ? FontWeight.w400 : FontWeight.w600,
      height: 1.3,
      color: watched
          ? theme.colorScheme.onSurfaceVariant
          : OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme)
          ? theme.colorScheme.onSurface
          : null,
    );
  }

  static TextStyle subtitleStyle(BuildContext context) {
    final theme = Theme.of(context);
    final library = LibraryLayout.adaptive(context);
    return TextStyle(
      fontSize: AppScope.of(context).television
          ? (library ? 14 : 13)
          : (library ? 13 : 12),
      height: 1.3,
      color: theme.colorScheme.onSurfaceVariant,
    );
  }

  static double minimumCoverHeight(BuildContext context) =>
      LibraryLayout.adaptive(context)
      ? LibraryLayout.target(context).height
      : 0;

  static double captionGap(BuildContext context) =>
      LibraryLayout.adaptive(context) ? 7 : 4;

  static double subtitleHeight(BuildContext context) {
    final style = subtitleStyle(context);
    return MediaQuery.textScalerOf(context).scale(style.fontSize!) *
        style.height!;
  }

  static double titleHeight(
    BuildContext context,
    String title,
    double width,
    int maxLines, {
    bool watched = false,
  }) {
    final defaults = DefaultTextStyle.of(context);
    final painter = TextPainter(
      text: TextSpan(
        text: title,
        style: defaults.style.merge(titleStyle(context, watched: watched)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textHeightBehavior: defaults.textHeightBehavior,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: math.max(0, width - _lineInset * 2));
    final height = painter.height;
    painter.dispose();
    return height;
  }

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
        ? (titleLines > 0 ? 2 : 0) + subtitleHeight(context)
        : 0.0;
    final gap = titleLines > 0 || showSubtitle ? captionGap(context) : 0;
    final cover = math.max(minimumCoverHeight(context), width / coverAspect);
    return (cover + gap + title + subtitle).ceilToDouble();
  }

  @override
  Widget build(BuildContext context) => _PosterButton(
    coverAspect: coverAspect,
    radius: radius,
    cover: DramaCover(
      drama: drama,
      badgeText: badgeText,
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
      if (badgeText != null) ...[
        if (subtitle?.isNotEmpty ?? false) subtitle!,
        if (badgeText!.isNotEmpty) badgeText!,
      ] else if (drama.episodes > 0)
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
      if (titleLines > 0 || showSubtitle) SizedBox(height: captionGap(context)),
      if (titleLines > 0)
        _line(
          context,
          drama.title,
          titleStyle(context, watched: watched),
          titleLines,
        ),
      if (showSubtitle) ...[
        if (titleLines > 0) const SizedBox(height: 2),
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
    this.titleMaxLines = 1,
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
  final int titleMaxLines;

  static double extentFor(
    BuildContext context,
    double width, {
    bool overlayCaption = false,
    double coverAspect = defaultCoverAspect,
    String? title,
    int titleMaxLines = 1,
  }) {
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = DramaTile.titleStyle(context);
    final titleHeight = title != null && titleMaxLines > 1
        ? DramaTile.titleHeight(context, title, width, titleMaxLines)
        : scaler.scale(titleStyle.fontSize!) * titleStyle.height!;
    final caption = DramaTile.subtitleHeight(context);
    final extent =
        math.max(DramaTile.minimumCoverHeight(context), width / coverAspect) +
        _gap(context) +
        titleHeight +
        (overlayCaption ? 0 : 2 + caption);
    return LibraryLayout.active(context) ? extent : extent.ceilToDouble();
  }

  static double _gap(BuildContext context) =>
      LibraryLayout.active(context) ? DramaTile.captionGap(context) : 8;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final compactLabels = isle || OperationSkin.isPictorial(theme);
    final adaptive = compactLabels || LibraryLayout.active(context);
    final radius = DramaCover.radiusFor(
      theme,
      isle ? IsleTheme.thumbnailRadius : _coverRadius,
    );
    final television = AppScope.of(context).television;
    final overlay = overlayCaption;
    return SizedBox(
      width: width,
      child: _PosterButton(
        radius: radius,
        coverAspect: coverAspect,
        cover: Stack(
          fit: StackFit.expand,
          children: [
            DramaCover(drama: drama, radius: radius, details: false),
            if (compactLabels && selected == null)
              DramaPlaybackMark(drama: drama, showProgress: progress == null),
            if (tag case final tag?)
              Positioned(
                left: 8,
                right: adaptive && selected != null
                    ? 38
                    : adaptive && badge != null
                    ? width * .5 + 2
                    : 8,
                top: 8,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(
                        alpha: compactLabels ? 0.72 : 0.58,
                      ),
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
                  constraints: adaptive
                      ? BoxConstraints(
                          maxWidth: math.max(
                            0.0,
                            tag == null ? width - 16 : width * .5 - 10,
                          ),
                        )
                      : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: compactLabels ? colors.primaryFixed : colors.primary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badge,
                    maxLines: adaptive ? 1 : null,
                    overflow: adaptive ? TextOverflow.ellipsis : null,
                    style: TextStyle(
                      color: compactLabels
                          ? colors.onPrimaryFixed
                          : colors.onPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            if (television && !compactLabels)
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
                    height: adaptive
                        ? MediaQuery.textScalerOf(context).scale(12) * 1.3 +
                              (television ? 40 : 28)
                        : television
                        ? 64
                        : (coverAspect > 1 ? 40 : 54),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.vertical(
                        bottom: Radius.circular(radius),
                      ),
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        stops: compactLabels ? const [0, .68, 1] : null,
                        colors: [
                          Colors.black.withValues(alpha: 0.78),
                          if (compactLabels) const Color(0xAA000000),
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
                left: television ? 8 : radius,
                right: television ? 8 : radius,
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
                      borderRadius: BorderRadius.circular(radius),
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
          SizedBox(height: _gap(context)),
          _line(
            context,
            drama.title,
            DramaTile.titleStyle(context),
            titleMaxLines,
            fixedHeight: titleMaxLines == 1,
          ),
          if (overlay == null || overlay.isEmpty) ...[
            const SizedBox(height: 2),
            _line(context, caption, DramaTile.subtitleStyle(context), 1),
          ],
        ],
      ),
    );
  }
}
