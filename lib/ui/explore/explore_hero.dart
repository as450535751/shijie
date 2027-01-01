import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../cover_blur.dart';
import '../shell/app_shell.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/cover_aspect_cache.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/focus_ring.dart';

class ExploreHighlights extends StatefulWidget {
  const ExploreHighlights({
    super.key,
    required this.items,
    required this.onPlay,
    required this.onDetail,
  });

  final List<Drama> items;
  final ValueChanged<Drama> onPlay;
  final ValueChanged<Drama> onDetail;

  @override
  State<ExploreHighlights> createState() => _ExploreHighlightsState();
}

class _ExploreHighlightsState extends State<ExploreHighlights> {
  String? _chosen;
  double _drag = 0;

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final index = math.max(0, items.indexWhere((d) => d.id == _chosen));
    final drama = items[index];
    final tv = AppScope.of(context).television;
    final selectable = items.length > 1 && !tv;
    void select(int value) =>
        setState(() => _chosen = items[value % items.length].id);
    final year = RegExp(r'^\d{4}').stringMatch(drama.onlineDate);
    return GestureDetector(
      excludeFromSemantics: true,
      onHorizontalDragStart: selectable ? (_) => _drag = 0 : null,
      onHorizontalDragUpdate: selectable ? (d) => _drag += d.delta.dx : null,
      onHorizontalDragEnd: selectable
          ? (d) {
              final delta = _drag + (d.primaryVelocity ?? 0) * .08;
              if (delta.abs() > 32) select(index + (delta < 0 ? 1 : -1));
            }
          : null,
      child: _HighlightBanner(
        drama: drama,
        meta: [
          ?year,
          if (drama.category.isNotEmpty)
            drama.category
          else if (drama.tags.isNotEmpty)
            drama.tags.first,
          if (drama.episodes > 0) tr('共 {0} 集', [drama.episodes]),
        ].join('  ·  '),
        onPlay: () => widget.onPlay(drama),
        onDetail: () => widget.onDetail(drama),
        indicators: !selectable
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < items.length; i++)
                    Semantics(
                      selected: i == index,
                      child: FocusRing(
                        radius: 12,
                        offset: -3,
                        child: IconButton(
                          tooltip: tr('推荐 {0}', [i + 1]),
                          onPressed: () => select(i),
                          padding: const EdgeInsets.only(top: 14),
                          style: IconButton.styleFrom(
                            minimumSize: IsleTheme.touchTarget,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            foregroundColor: Colors.white,
                          ),
                          icon: AnimatedContainer(
                            duration: Motion.of(context, Motion.short),
                            width: index == i ? 12 : 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: index == i ? Colors.white : Colors.white54,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

class _HighlightBanner extends StatelessWidget {
  const _HighlightBanner({
    required this.drama,
    required this.meta,
    required this.onPlay,
    required this.onDetail,
    this.indicators,
  });
  final Drama drama;
  final String meta;
  final VoidCallback onPlay;
  final VoidCallback onDetail;
  final Widget? indicators;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final height = switch (AppScope.formFactorOf(context)) {
        FormFactor.television => 270.0,
        FormFactor.pad => 247.0,
        FormFactor.window => (MediaQuery.sizeOf(context).height * .24).clamp(
          205.0,
          315.0,
        ),
        FormFactor.phone => (width / 1.76).clamp(160.0, 225.0),
      };
      return CoverAspectBuilder(
        dramaIds: [drama.id],
        builder: (context) => _banner(
          context,
          width,
          height,
          wide: (CoverAspectCache.of(drama.id) ?? 0) >= 1.3,
        ),
      );
    },
  );

  Widget _banner(
    BuildContext context,
    double width,
    double height, {
    required bool wide,
  }) {
    final form = AppScope.formFactorOf(context);
    final tv = form == FormFactor.television;
    final desktop = form != FormFactor.phone && width >= 480;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final dark = theme.brightness == Brightness.dark;
    final backdrop = dark ? colors.surface : colors.onSurface;
    final ink = dark ? colors.onSurface : colors.surface;
    final small = width < 330;
    final action = tr('立即观看');
    final obscured =
        CoverBlurScope.of(context)?.blurs(drama, explore: true) ?? false;
    final left = tv
        ? 42.0
        : desktop
        ? 34.0
        : small
        ? 13.0
        : 18.0;
    final top = tv
        ? 31.0
        : desktop
        ? 25.0
        : 14.0;
    final bottom = pictorial && indicators != null
        ? 48.0
        : tv
        ? 46.0
        : desktop
        ? 36.0
        : 26.0;
    final button = tv
        ? 62.0
        : desktop
        ? 50.0
        : 44.0;
    final end = tv
        ? 40.0
        : desktop
        ? 27.0
        : 14.0;
    final posterWidth = math.min(height * IsleTheme.posterAspect, width * .36);
    final titleSize = tv
        ? 44.0
        : desktop
        ? 36.0
        : small
        ? 23.0
        : 27.0;
    final metaSize = tv
        ? 20.0
        : desktop
        ? 15.0
        : 12.0;
    final shadow = pictorial
        ? null
        : const [
            Shadow(
              color: Color(0xAA061731),
              blurRadius: 6,
              offset: Offset(0, 1),
            ),
          ];
    final titleStyle = TextStyle(
      color: pictorial ? ink : Colors.white,
      shadows: shadow,
      fontSize: metaSize,
    );
    final radius = pictorial
        ? PictorialTheme.posterRadius
        : IsleTheme.bannerRadius;
    final textEnd = math.max(
      end + button + 10,
      wide ? width * .22 : posterWidth + 8,
    );
    return FocusRing(
      radius: radius,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: ColoredBox(
          color: pictorial ? backdrop : const Color(0xFF040F28),
          child: Stack(
            children: [
              if (!wide && !obscured && !pictorial)
                Positioned.fill(
                  child: CoverBackdrop(drama: drama, opacity: .62),
                ),
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                left: wide ? 0 : null,
                width: wide ? null : posterWidth,
                child: DramaCover(
                  drama: drama,
                  radius: 0,
                  details: false,
                  exploreBlur: true,
                ),
              ),
              if (pictorial && wide)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        stops: const [0, .78, 1],
                        colors: [
                          backdrop.withValues(alpha: .90),
                          backdrop.withValues(alpha: .75),
                          backdrop.withValues(alpha: .28),
                        ],
                      ),
                    ),
                  ),
                )
              else if (!pictorial) ...[
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: desktop || !wide
                          ? const LinearGradient(
                              stops: [0, .38, .7, 1],
                              colors: [
                                Color(0xC9010C23),
                                Color(0x75030A1D),
                                Color(0x22030A1D),
                                Colors.transparent,
                              ],
                            )
                          : const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [0, .26, .44, .65, 1],
                              colors: [
                                Color(0x55020819),
                                Colors.transparent,
                                Colors.transparent,
                                Color(0x68030917),
                                Color(0xD4040813),
                              ],
                            ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: desktop
                          ? const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [.65, 1],
                              colors: [Colors.transparent, Color(0x91051024)],
                            )
                          : const LinearGradient(
                              stops: [0, .60],
                              colors: [Color(0x36050A1E), Colors.transparent],
                            ),
                    ),
                  ),
                ),
              ],
              Container(
                width: double.infinity,
                alignment: Alignment.bottomLeft,
                constraints: BoxConstraints(minHeight: height),
                padding: EdgeInsets.fromLTRB(
                  left,
                  top +
                      MediaQuery.textScalerOf(context).scale(metaSize) * 1.6 +
                      12,
                  textEnd,
                  bottom,
                ),
                child: Visibility(
                  visible: !obscured,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: desktop ? 10 : 6,
                    children: [
                      Text(
                        drama.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle.copyWith(
                          fontSize: titleSize,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1,
                          height: 1.25,
                        ),
                      ),
                      if (meta.isNotEmpty)
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle,
                        ),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: top,
                left: left,
                right: pictorial ? textEnd : end,
                child: Row(
                  spacing: 4,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 16,
                      color: pictorial ? ink : Colors.white,
                      shadows: shadow,
                    ),
                    Expanded(
                      child: Text(
                        tr('今日推荐'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: pictorial
                            ? PictorialTheme.heading(titleStyle)
                            : titleStyle.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned.fill(
                child: Material(
                  type: MaterialType.transparency,
                  child: Semantics(
                    button: true,
                    label: obscured ? tr('详情') : '${tr('详情')} · ${drama.title}',
                    child: InkWell(onTap: onDetail),
                  ),
                ),
              ),
              if (indicators != null)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: pictorial
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                              color: backdrop.withValues(alpha: .8),
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(
                                  PictorialTheme.controlRadius,
                                ),
                              ),
                            ),
                            child: indicators,
                          )
                        : indicators,
                  ),
                ),
              Positioned(
                bottom: pictorial
                    ? bottom
                    : tv
                    ? 46
                    : desktop
                    ? 29
                    : 26,
                right: end,
                child: FocusRing(
                  radius: button / 2,
                  child: IconButton.filled(
                    autofocus: tv && ShellForeground.of(context),
                    tooltip: obscured ? action : '$action · ${drama.title}',
                    onPressed: onPlay,
                    style: IconButton.styleFrom(
                      shape: const CircleBorder(),
                      fixedSize: Size.square(button),
                      padding: EdgeInsets.zero,
                      backgroundColor: pictorial
                          ? colors.primaryFixed
                          : Colors.white,
                      foregroundColor: pictorial
                          ? colors.onPrimaryFixed
                          : const Color(0xFF121C2B),
                    ),
                    icon: Icon(Icons.play_arrow_rounded, size: tv ? 36 : 28),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
