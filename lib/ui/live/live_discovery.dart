import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/focus_ring.dart';
import 'live_image.dart';
import 'live_library.dart';
import 'search/live_search.dart';

class LiveDiscoveryLayout {
  LiveDiscoveryLayout(BuildContext context, BoxConstraints bounds)
    : inset = insetFor(context, bounds.maxWidth),
      _width = bounds.maxWidth,
      _height = bounds.maxHeight,
      _font = MediaQuery.textScalerOf(context).scale(14),
      _tv = AppScope.of(context).television,
      _cardScale = AppScope.desktopCardWidthScaleOf(context);

  static double insetFor(BuildContext context, double width) {
    final theme = Theme.of(context);
    final base = OperationSkin.isPictorial(theme)
        ? PictorialTheme.pageInset
        : OperationSkin.isIsle(theme)
        ? IsleTheme.contentInset(context)
        : width < 600
        ? 14.0
        : 24.0;
    return math.max((width - 1680) / 2, math.min(base, width * .06));
  }

  final double inset;
  final double _width;
  final double _height;
  final double _font;
  final bool _tv;
  final double _cardScale;

  double get contentWidth => _width - inset * 2;
  double get tabWidth => 56 + (englishActive ? 5.2 : 3.5) * _font;
  double get filterWidth => 202 + 10 * _font;
  bool get scrollTools => _height < 174 + _font * 6 || contentWidth < 220;

  int _columns(double minimum, int limit) =>
      ((contentWidth + _gap) / (minimum + _gap)).floor().clamp(1, limit);

  int get listColumns => _columns((_tv ? 310 : 248) + _font * 9, 4);
  int get _coverColumns => _tv
      ? _columns(210 + _font * 7, 6)
      : math.max(
          _columns(64 + _font * 6, 2),
          _columns(148 * _cardScale + _font * 7, 6),
        );

  int coverColumnsFor(int count) =>
      count == 1 && contentWidth <= 480 ? 1 : _coverColumns;

  bool useCovers(Iterable<LiveChannel> channels) {
    if (channels.isEmpty || contentWidth < 120) return false;
    final sample = channels.take(_coverColumns * 2);
    final covers = sample.where(
      (channel) => liveHttpUri(channel.room.cover)?.userInfo.isEmpty == true,
    );
    return covers.length * 2 >= sample.length;
  }
}

const _gap = 12.0;

class LiveDiscoveryPickerLabel extends StatelessWidget {
  const LiveDiscoveryPickerLabel({
    super.key,
    required this.icon,
    required this.text,
    this.compactText,
  });

  final IconData icon;
  final String text;
  final String? compactText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final compact = bounds.maxWidth < 80;
        final label =
            bounds.maxWidth <
                46 + 10 * MediaQuery.textScalerOf(context).scale(14)
            ? compactText ?? text
            : text;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!compact) ...[
              Icon(icon, color: theme.colorScheme.primary, size: 19),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                label,
                semanticsLabel: text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            if (bounds.maxWidth >= 24)
              Icon(
                Icons.expand_more_rounded,
                color: theme.colorScheme.primary,
                size: 20,
              ),
          ],
        );
      },
    );
  }
}

class LiveDiscoveryResume extends StatelessWidget {
  const LiveDiscoveryResume({
    super.key,
    required this.title,
    required this.source,
    required this.favorite,
    required this.onToggleFavorite,
    required this.onOpen,
  });

  final String title;
  final String source;
  final bool favorite;
  final VoidCallback onToggleFavorite;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final radius = OperationSkin.isPictorial(theme)
        ? PictorialTheme.groupRadius
        : OperationSkin.isIsle(theme)
        ? IsleTheme.groupRadius
        : 18.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: FocusRing(
        radius: radius,
        offset: 0,
        scale: 1,
        child: OperationSurface(
          color: colors.primaryContainer,
          borderRadius: BorderRadius.circular(radius),
          grouped: true,
          child: _ChannelTarget(
            favorite: favorite,
            onToggleFavorite: onToggleFavorite,
            onOpen: onOpen,
            child: LayoutBuilder(
              builder: (context, bounds) {
                final showSource =
                    source.isNotEmpty &&
                    bounds.maxWidth >
                        MediaQuery.textScalerOf(context).scale(16) * 24;
                final foreground = OperationSkin.isFrosted(theme)
                    ? colors.primary
                    : colors.onPrimaryContainer;
                return Container(
                  constraints: const BoxConstraints(minHeight: 54),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  child: Row(
                    spacing: 10,
                    children: [
                      Icon(
                        Icons.play_circle_fill_rounded,
                        size: 28,
                        color: foreground,
                      ),
                      Expanded(
                        child: Text(
                          tr('继续上次 · {0}', [title]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: foreground,
                          ),
                        ),
                      ),
                      if (showSource)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: bounds.maxWidth * .3,
                          ),
                          child: Text(
                            source,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: foreground,
                            ),
                          ),
                        ),
                      if (bounds.maxWidth > 140)
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: foreground,
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _ChannelTarget extends StatelessWidget {
  const _ChannelTarget({
    required this.favorite,
    required this.onOpen,
    required this.onToggleFavorite,
    required this.child,
  });

  final bool favorite;
  final VoidCallback onOpen;
  final VoidCallback onToggleFavorite;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    onLongPressHint: favorite ? tr('取消收藏') : tr('收藏频道'),
    child: Tooltip(
      message: favorite ? tr('长按取消收藏') : tr('长按收藏频道'),
      triggerMode: TooltipTriggerMode.manual,
      excludeFromSemantics: true,
      child: InkWell(
        onTap: onOpen,
        onLongPress: onToggleFavorite,
        hoverColor: IsleTheme.tileHover(Theme.of(context)),
        child: child,
      ),
    ),
  );
}

class LiveDiscoveryGrid extends StatelessWidget {
  const LiveDiscoveryGrid({
    super.key,
    required this.count,
    required this.columns,
    required this.itemBuilder,
  });

  final int count;
  final int columns;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) => SliverList.builder(
    itemCount: (count + columns - 1) ~/ columns,
    itemBuilder: (context, row) => Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: _gap,
        children: [
          for (var column = 0; column < columns; column++)
            if (row * columns + column < count)
              Expanded(child: itemBuilder(context, row * columns + column))
            else
              const Spacer(),
        ],
      ),
    ),
  );
}

class LiveDiscoveryCard extends StatelessWidget {
  const LiveDiscoveryCard({
    super.key,
    required this.repository,
    required this.channel,
    required this.title,
    required this.favorite,
    required this.onToggleFavorite,
    required this.gallery,
    required this.onOpen,
    this.favoriteGroup,
    this.programmes = const [],
    this.playable = true,
    this.showSource = false,
    this.actions = const [],
  });

  final AppRepository repository;
  final LiveChannel channel;
  final String title;
  final bool favorite;
  final VoidCallback onToggleFavorite;
  final String? favoriteGroup;
  final List<LiveProgramme> programmes;
  final bool playable;
  final bool gallery;
  final bool showSource;
  final VoidCallback onOpen;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tv = AppScope.of(context).television;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = pictorial
        ? PictorialTheme.groupRadius
        : isle
        ? IsleTheme.groupRadius
        : 16.0;
    final font = MediaQuery.textScalerOf(context).scale(tv ? 18 : 14);
    final room = channel.room;
    final imported = channel.source == importedLiveSource;
    final image = liveHttpUri(room.image);
    final cover = room.cover.isNotEmpty && image?.userInfo.isEmpty == true;
    final name = [
      title,
      room.nick,
      tr('频道'),
    ].firstWhere((s) => s.trim().isNotEmpty);
    final byline = <String>{
      if (showSource) imported ? tr('导入频道') : channel.sourceName.trim(),
      room.nick.trim(),
      room.area.trim(),
      channel.group.trim(),
      if (favoriteGroup != null) favoriteGroup!.trim(),
      room.name.trim(),
    }..removeAll(['', name.trim()]);
    final audience = room.watching > 0
        ? tr('{0} 人观看', [room.watching])
        : room.popularity > 0
        ? tr('热度 {0}', [room.popularity])
        : '';
    final caption = theme.textTheme.bodySmall?.copyWith(
      fontSize: tv ? 16 : 12,
      height: 1.25,
      color: colors.onSurfaceVariant,
    );
    final target = tv ? 52.0 : kMinInteractiveDimension;
    final buttons = [
      for (final action in actions)
        SizedBox(
          width: target,
          height: kMinInteractiveDimension,
          child: FocusRing(
            radius: pictorial ? PictorialTheme.controlRadius : 12,
            scale: 1,
            offset: -2,
            child: action,
          ),
        ),
    ];
    return OperationSurface(
      color: pictorial ? colors.surfaceContainer : colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(
        color: colors.outlineVariant.withValues(alpha: isle ? .72 : 1),
      ),
      grouped: true,
      child: LayoutBuilder(
        builder: (context, bounds) {
          final width = bounds.maxWidth;
          final artworkWidth = gallery
              ? width
              : cover
              ? (width * .37).clamp(72.0, 190.0)
              : math.min(width * .22, tv ? 76.0 : 56.0);
          final thumbnail = !gallery && width >= 84 + 5 * font;
          final buttonWidth = buttons.length * target;
          final inline =
              width >=
              buttonWidth + (thumbnail ? artworkWidth + 10 : 0) + 18 + 5 * font;
          final status = playable ? room.liveStatus : null;
          final info = [
            if (!gallery && status != null) status ? tr('在播') : tr('未开播'),
            ...byline,
            if (!gallery && audience.isNotEmpty) audience,
          ].join(' · ');
          final art = _Artwork(
            width: artworkWidth,
            landscape: gallery || cover,
            status: gallery ? status : null,
            audience: gallery ? audience : '',
            repository: repository,
            channel: channel,
            uri: image,
          );
          final text = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: tv ? 18 : 14,
                  height: 1.25,
                  color: colors.onSurface,
                ),
              ),
              if (!playable)
                Text(
                  tr('频道不可用，请检查权限或重新导入'),
                  style: caption?.copyWith(color: colors.error),
                )
              else ...[
                if (info.isNotEmpty)
                  Text(
                    info,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: caption,
                  ),
                if (programmes.isNotEmpty)
                  _ProgrammeStrip(programmes: programmes, caption: caption),
              ],
            ],
          );
          final open = FocusRing(
            radius: radius,
            offset: -3,
            scale: 1,
            child: _ChannelTarget(
              favorite: favorite,
              onToggleFavorite: onToggleFavorite,
              onOpen: onOpen,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (gallery) art,
                  Container(
                    constraints: BoxConstraints(minHeight: gallery ? 48 : 56),
                    padding: EdgeInsetsDirectional.fromSTEB(
                      10,
                      gallery ? 6 : 8,
                      inline && buttons.isNotEmpty ? buttonWidth : 10,
                      gallery ? 6 : 8,
                    ),
                    child: Row(
                      spacing: 10,
                      children: [
                        if (thumbnail) art,
                        Expanded(child: text),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
          if (buttons.isEmpty) return open;
          final controls = Wrap(
            alignment: WrapAlignment.end,
            children: buttons,
          );
          if (!inline) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [open, controls],
            );
          }
          return Stack(
            alignment: gallery
                ? AlignmentDirectional.bottomEnd
                : AlignmentDirectional.centerEnd,
            children: [open, controls],
          );
        },
      ),
    );
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork({
    required this.width,
    required this.landscape,
    required this.status,
    required this.audience,
    required this.repository,
    required this.channel,
    required this.uri,
  });

  final double width;
  final bool landscape;
  final bool? status;
  final String audience;
  final AppRepository repository;
  final LiveChannel channel;
  final Uri? uri;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final room = channel.room;
    final height = landscape ? width * 9 / 16 : width;
    final stats = [
      if (status case final live?) live ? tr('在播') : tr('未开播'),
      if (audience.isNotEmpty) audience,
    ].join(' · ');
    final kind = room.cover.isNotEmpty
        ? 'live'
        : room.logo.isNotEmpty
        ? 'icon'
        : 'avatar';
    final size = landscape && kind != 'live' ? height * .58 : width;
    final fallback = Center(
      child: Icon(
        channel.source == importedLiveSource
            ? Icons.live_tv_rounded
            : Icons.sensors_rounded,
        size: (height * .45).clamp(20.0, 54.0),
        color: colors.primary,
      ),
    );
    final image = uri == null || uri!.userInfo.isNotEmpty
        ? fallback
        : LiveImage(
            repository: repository,
            source: channel.source,
            kind: kind,
            url: uri.toString(),
            width: size,
            height: kind == 'live' ? height : size,
            cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
            excludeFromSemantics: true,
            placeholder: fallback,
          );
    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          pictorial ? PictorialTheme.posterRadius : IsleTheme.thumbnailRadius,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    colors.primaryContainer,
                    colors.surfaceContainerHigh,
                  ],
                ),
              ),
              child: kind == 'live'
                  ? image
                  : Center(
                      child: kind == 'avatar' ? ClipOval(child: image) : image,
                    ),
            ),
            if (stats.isNotEmpty)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: DecoratedBox(
                  decoration: pictorial
                      ? const BoxDecoration(color: Colors.black87)
                      : const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Colors.black87],
                          ),
                        ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(9, pictorial ? 5 : 16, 9, 6),
                    child: Row(
                      spacing: 5,
                      children: [
                        if (status == true)
                          const Icon(
                            Icons.graphic_eq_rounded,
                            size: 14,
                            color: Colors.white,
                          ),
                        Expanded(
                          child: Text(
                            stats,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              shadows: const [
                                Shadow(color: Colors.black54, blurRadius: 3),
                              ],
                            ),
                          ),
                        ),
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

class _ProgrammeStrip extends StatefulWidget {
  const _ProgrammeStrip({required this.programmes, required this.caption});
  final List<LiveProgramme> programmes;
  final TextStyle? caption;

  @override
  State<_ProgrammeStrip> createState() => _ProgrammeStripState();
}

class _ProgrammeStripState extends State<_ProgrammeStrip> {
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _timer?.cancel();
    if (TickerMode.valuesOf(context).enabled) {
      _timer = Timer.periodic(
        const Duration(minutes: 1),
        (_) => setState(() {}),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final colors = Theme.of(context).colorScheme;
    final current = widget.programmes
        .where((entry) => !entry.start.isAfter(now) && entry.stop.isAfter(now))
        .firstOrNull;
    final next = widget.programmes
        .where((entry) => entry.start.isAfter(now))
        .firstOrNull;
    final span = current?.stop.difference(current.start).inMilliseconds ?? 0;
    final local = MaterialLocalizations.of(context);
    String nextTime(LiveProgramme entry) {
      final time = local.formatTimeOfDay(
        TimeOfDay.fromDateTime(entry.start),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      return DateUtils.isSameDay(entry.start, now)
          ? time
          : '${local.formatShortDate(entry.start)} $time';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        if (current != null) ...[
          Text(
            tr('当前：{0}', [current.title]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: widget.caption?.copyWith(
              color: colors.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (span > 0)
            LinearProgressIndicator(
              value: (now.difference(current.start).inMilliseconds / span)
                  .clamp(0.0, 1.0),
              borderRadius: BorderRadius.circular(2),
              minHeight: 3,
              backgroundColor: colors.surfaceContainerHighest,
            ),
        ],
        if (next != null)
          Text(
            tr('下一档：{0}', ['${nextTime(next)} · ${next.title}']),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: widget.caption,
          ),
      ],
    );
  }
}

class LiveDiscoverySearchResults extends StatelessWidget {
  const LiveDiscoverySearchResults({
    super.key,
    required this.controller,
    required this.pending,
    required this.onSelected,
    required this.empty,
    required this.layout,
    required this.favoriteKeys,
  });

  final LiveSearchController controller;
  final LiveSearchState? pending;
  final void Function(LiveSearchSelection, {required bool toggleFavorite})
  onSelected;
  final Widget empty;
  final LiveDiscoveryLayout layout;
  final Set<String> favoriteKeys;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final state = controller.state;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      Widget heading(String name) => SliverToBoxAdapter(
        child: Semantics(
          header: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              name,
              style: theme.textTheme.titleMedium?.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      );
      Widget results(List<LiveSearchResult> items) {
        final gallery = layout.useCovers(items.map((item) => item.channel));
        return LiveDiscoveryGrid(
          columns: gallery
              ? layout.coverColumnsFor(items.length)
              : layout.listColumns,
          count: items.length,
          itemBuilder: (context, index) {
            final result = items[index];
            void select({required bool toggleFavorite}) {
              final selection = controller.select(result);
              if (selection != null) {
                onSelected(selection, toggleFavorite: toggleFavorite);
              }
            }

            return LiveDiscoveryCard(
              key: ValueKey(result.key),
              repository: AppScope.of(context).repository,
              channel: result.channel,
              title: result.room.name,
              gallery: gallery,
              favorite: favoriteKeys.contains(result.key),
              onOpen: () => select(toggleFavorite: false),
              onToggleFavorite: () => select(toggleFavorite: true),
            );
          },
        );
      }

      final slivers = <Widget>[
        if (state.error.isNotEmpty)
          SliverToBoxAdapter(
            child: Text(state.error, style: TextStyle(color: colors.error)),
          ),
        if (state.localResults.isNotEmpty) ...[
          heading(tr('导入频道')),
          results(state.localResults),
        ],
        for (final source in state.sources.values)
          if (source.results.isNotEmpty ||
              source.loading ||
              source.hasError ||
              source.hasMore) ...[
            heading(source.source.name),
            if (source.results.isNotEmpty) results(source.results),
            if (source.hasError)
              SliverToBoxAdapter(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  children: [
                    Text(source.error, style: TextStyle(color: colors.error)),
                    TextButton(
                      onPressed: () => controller.retry(source.source.id),
                      child: Text(tr('重试')),
                    ),
                  ],
                ),
              )
            else if (source.hasMore)
              SliverToBoxAdapter(
                child: Center(
                  child: TextButton(
                    onPressed: () => controller.loadMore(source.source.id),
                    child: Text(source.loading ? tr('加载中…') : tr('加载更多')),
                  ),
                ),
              )
            else if (source.loading)
              const SliverToBoxAdapter(child: LinearProgressIndicator()),
          ],
      ];
      if (slivers.isEmpty) {
        return SliverFillRemaining(
          hasScrollBody: false,
          child: state.loading || identical(state, pending)
              ? const Center(child: CircularProgressIndicator())
              : empty,
        );
      }
      return SliverMainAxisGroup(slivers: slivers);
    },
  );
}
