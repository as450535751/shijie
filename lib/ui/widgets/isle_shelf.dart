import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import 'cover_image.dart';
import 'focus_ring.dart';

class IsleSectionHeader extends StatelessWidget {
  const IsleSectionHeader({
    super.key,
    required this.title,
    this.action,
    this.onTap,
  });

  final String title;
  final String? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final form = AppScope.formFactorOf(context);
    final television = form == FormFactor.television;
    final phone = form == FormFactor.phone;
    return Padding(
      padding: EdgeInsets.only(
        top: television
            ? 15
            : phone
            ? 10
            : 12,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: television ? 48 : 44),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontSize: television ? 26 : 21,
                  ),
                ),
              ),
            ),
            if (onTap != null)
              Flexible(
                flex: 0,
                child: FocusRing(
                  radius: 10,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.only(left: 10),
                      textStyle: TextStyle(fontSize: television ? 18 : 14),
                    ),
                    onPressed: onTap,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(action ?? tr('全部')),
                        const Icon(Icons.chevron_right_rounded, size: 17),
                      ],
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

class IsleRecentRow extends StatelessWidget {
  const IsleRecentRow({
    super.key,
    required this.entries,
    required this.onPlay,
    required this.onDetail,
    this.discovery = false,
  });

  final List<WatchEntry> entries;
  final ValueChanged<Drama> onPlay;
  final ValueChanged<Drama> onDetail;
  final bool discovery;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final form = AppScope.formFactorOf(context);
    final tv = form == FormFactor.television;
    final rail =
        (form == FormFactor.pad || form == FormFactor.window) &&
        MediaQuery.sizeOf(context).width < 840;
    final wide = discovery && !rail && form != FormFactor.phone;
    final columns = wide ? 4 : 2;
    final gap = tv
        ? 22.0
        : wide
        ? 17.0
        : 12.0;
    return Padding(
      padding: EdgeInsets.only(
        top: tv
            ? 10
            : wide
            ? 8
            : 4,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: gap,
        children: [
          for (var i = 0; i < columns; i++)
            Expanded(
              child: i < entries.length
                  ? _card(
                      context,
                      entries[i],
                      tv
                          ? 2.16
                          : rail
                          ? 2.13
                          : 16 / 9,
                    )
                  : const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, WatchEntry entry, double aspect) {
    final theme = Theme.of(context);
    final drama = entry.drama;
    final timing =
        entry.duration.isFinite &&
        entry.duration > 0 &&
        entry.position.isFinite;
    final label = entry.finished
        ? tr('已看完')
        : timing
        ? tr('剩 {0} 分钟', [
            (math.max(0, entry.duration - entry.position) / 60).ceil(),
          ])
        : '';
    final episode =
        !(entry.singleEpisode ?? (drama.episodes == 1)) && entry.episode > 0;
    const radius = IsleTheme.thumbnailRadius;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FocusRing(
          radius: radius,
          child: Semantics(
            button: true,
            label: tr('继续播放：{0}', [drama.title]),
            child: AspectRatio(
              aspectRatio: aspect,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DramaCover(
                      drama: drama,
                      radius: 0,
                      details: false,
                      exploreBlur: discovery,
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: [.55, 1],
                          colors: [Colors.transparent, Color(0x96000000)],
                        ),
                      ),
                    ),
                    if (label.isNotEmpty)
                      Positioned(
                        left: 8,
                        right: 8,
                        bottom: 7,
                        child: Text(
                          label,
                          maxLines: 1,
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    if (timing)
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: LinearProgressIndicator(
                          minHeight: 3,
                          value: entry.finished
                              ? 1
                              : (entry.position / entry.duration).clamp(0, 1),
                          color: theme.colorScheme.primary,
                          backgroundColor: Colors.white38,
                          stopIndicatorColor: Colors.transparent,
                        ),
                      ),
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(onTap: () => onPlay(drama)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        FocusRing(
          radius: radius,
          child: Semantics(
            button: true,
            hint: tr('详情'),
            child: InkWell(
              borderRadius: BorderRadius.circular(radius),
              onTap: () => onDetail(drama),
              child: Container(
                alignment: Alignment.topLeft,
                padding: const EdgeInsets.only(top: 7),
                constraints: BoxConstraints(
                  minHeight: AppScope.of(context).television ? 48 : 44,
                ),
                child: Row(
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Text(
                        drama.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          height: 1.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (episode)
                      Flexible(
                        fit: FlexFit.loose,
                        child: Text(
                          tr('第 {0} 集', [entry.episode]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
