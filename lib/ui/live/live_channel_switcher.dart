import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/focus_ring.dart' show FocusRing, KeyboardControls;
import 'live_image.dart';
import 'live_library.dart';
import 'live_panel.dart';

Future<LiveChannel?> showLiveChannelSwitcher(
  BuildContext context, {
  required Map<String, List<LiveChannel>> groups,
  required String playingKey,
  required LivePanelAnchor anchor,
  Map<String, String> aliases = const {},
  Map<String, String> groupNames = const {},
  LiveChannel? previous,
}) => showLivePanel<LiveChannel>(
  context,
  title: tr('切换频道'),
  compact: anchor,
  builder: (context) {
    final media = MediaQuery.of(context);
    final scale = media.textScaler;
    final lineHeight = media.lineHeightScaleFactorOverride ?? 1.3;
    final extent = 12 + lineHeight * (scale.scale(15) + scale.scale(12));
    final rowHeight = math.max(52.0, extent.ceilToDouble());
    if (groups.isEmpty) return const SizedBox.shrink();
    return KeyboardControls(
      child: DefaultTabController(
        length: groups.length,
        animationDuration: Motion.of(context, Motion.short),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _GroupHeader(
              groups: groups,
              groupNames: groupNames,
              previous: previous,
            ),
            const Divider(height: 1),
            Flexible(
              child: Builder(
                builder: (context) {
                  final tabs = DefaultTabController.of(context);
                  return ListenableBuilder(
                    listenable: tabs,
                    builder: (context, child) {
                      final rows = groups.values.elementAt(tabs.index).length;
                      return SizedBox(
                        height:
                            math.max(1, rows) * rowHeight +
                            _listPadding.vertical,
                        child: child,
                      );
                    },
                    child: TabBarView(
                      children: [
                        for (final entry in groups.entries)
                          _ChannelList(
                            key: ValueKey(entry.key),
                            channels: entry.value,
                            aliases: aliases,
                            playingKey: playingKey,
                            rowHeight: rowHeight,
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  },
);

const _listPadding = EdgeInsets.symmetric(horizontal: 8, vertical: 6);

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.groups,
    required this.groupNames,
    this.previous,
  });

  final Map<String, List<LiveChannel>> groups;
  final Map<String, String> groupNames;
  final LiveChannel? previous;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final side = livePanelAtSide(media.size, media.viewPadding);
    final target = AppScope.of(context).television ? 52.0 : 48.0;
    final lineHeight = media.lineHeightScaleFactorOverride ?? 1.3;
    final height = math.max(48.0, media.textScaler.scale(15) * lineHeight + 18);
    void close() {
      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
    }

    void dismiss(DragEndDetails details) {
      if ((details.primaryVelocity ?? 0) > 250) close();
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragEnd: side ? null : dismiss,
      onHorizontalDragEnd: side ? dismiss : null,
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          Row(
            children: [
              Expanded(
                child: TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 5),
                  labelStyle: const TextStyle(
                    fontSize: 15,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                  labelColor: colors.primary,
                  unselectedLabelColor: colors.onSurfaceVariant,
                  indicatorColor: colors.primary,
                  dividerHeight: 0,
                  tabs: [
                    for (final entry in groups.entries)
                      Tab(
                        height: height - 2,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minWidth: target - 10),
                          child: Padding(
                            padding: EdgeInsets.only(top: side ? 0 : 6),
                            child: Text(
                              '${groupNames[entry.key] ?? tr(entry.key)}  ${entry.value.length}',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (previous case final channel?)
                SizedBox(
                  width: target,
                  height: 48,
                  child: IconButton(
                    tooltip: tr('返回上一频道'),
                    onPressed: () {
                      if (ModalRoute.of(context)?.isCurrent == true) {
                        Navigator.pop(context, channel);
                      }
                    },
                    icon: const Icon(Icons.swap_horiz_rounded),
                  ),
                ),
              SizedBox(
                width: target,
                height: 48,
                child: IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: close,
                  icon: CircleAvatar(
                    radius: 16,
                    backgroundColor: colors.surfaceContainerHigh,
                    foregroundColor: colors.onSurfaceVariant,
                    child: const Icon(Icons.close_rounded, size: 20),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
          if (!side)
            IgnorePointer(
              child: Container(
                width: 32,
                height: 4,
                margin: const EdgeInsets.only(top: 5),
                decoration: BoxDecoration(
                  color: colors.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ChannelList extends StatefulWidget {
  const _ChannelList({
    super.key,
    required this.channels,
    required this.aliases,
    required this.playingKey,
    required this.rowHeight,
  });

  final List<LiveChannel> channels;
  final Map<String, String> aliases;
  final String playingKey;
  final double rowHeight;

  @override
  State<_ChannelList> createState() => _ChannelListState();
}

class _ChannelListState extends State<_ChannelList>
    with AutomaticKeepAliveClientMixin {
  ScrollController? _scroll;
  late final _current = widget.channels.indexWhere(
    (c) => c.key == widget.playingKey,
  );
  double? _center;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final channels = widget.channels;
    if (channels.isEmpty) return Center(child: Text(tr('这个分组没有频道')));
    final rowHeight = widget.rowHeight;
    return LayoutBuilder(
      builder: (context, bounds) {
        final end =
            channels.length * rowHeight +
            _listPadding.vertical -
            bounds.maxHeight;
        final center =
            rowHeight * (_current + .5) +
            _listPadding.top -
            bounds.maxHeight / 2;
        final offset = end > 0 ? center.clamp(0.0, end) : 0.0;
        if (_scroll == null) {
          _scroll = ScrollController(
            initialScrollOffset: offset,
            keepScrollOffset: false,
          );
        } else if (_current >= 0 && _center != offset) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final scroll = _scroll!;
            if (!mounted || _center != offset || !scroll.hasClients) return;
            scroll.jumpTo(offset);
          });
        }
        _center = offset;
        return ListView.builder(
          controller: _scroll,
          padding: _listPadding,
          itemExtent: rowHeight,
          itemCount: channels.length,
          itemBuilder: (context, index) => _ChannelRow(
            channel: channels[index],
            alias: widget.aliases[channels[index].key],
            number: index + 1,
            playing: channels[index].key == widget.playingKey,
            showCover: bounds.maxWidth >= 260,
          ),
        );
      },
    );
  }
}

class _ChannelRow extends StatelessWidget {
  const _ChannelRow({
    required this.channel,
    this.alias,
    required this.number,
    required this.playing,
    required this.showCover,
  });

  final LiveChannel channel;
  final String? alias;
  final int number;
  final bool playing;
  final bool showCover;

  @override
  Widget build(BuildContext context) {
    final room = channel.room;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final filled = pictorial || IsleTheme.usesNeutralControls(theme);
    final radius = pictorial ? PictorialTheme.controlRadius : 10.0;
    final selection = filled
        ? colors.primaryContainer
        : colors.primary.withValues(alpha: .10);
    final onSelection = filled ? colors.onPrimaryContainer : colors.primary;
    final numberStyle = TextStyle(
      color: playing ? onSelection : colors.onSurfaceVariant,
      fontSize: 13,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final image = showCover ? liveHttpUri(room.image) : null;
    final details = [
      if (!playing && room.liveStatus == false) tr('未开播'),
      if (alias != null && alias != room.name) room.name,
      if (room.nick.isNotEmpty && room.nick != room.name) room.nick,
      channel.sourceName,
    ].join(' · ');
    final row = Semantics(
      selected: playing,
      button: true,
      child: Material(
        color: playing ? selection : Colors.transparent,
        borderRadius: BorderRadius.circular(radius),
        child: InkWell(
          borderRadius: BorderRadius.circular(radius),
          autofocus: playing,
          onTap: () {
            if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context, playing ? null : channel);
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '$number'.padLeft(2, '0'),
                      style: pictorial
                          ? PictorialTheme.number(numberStyle)
                          : numberStyle,
                    ),
                  ),
                ),
                if (image != null) ...[
                  const SizedBox(width: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(
                      pictorial ? PictorialTheme.posterRadius : 7,
                    ),
                    child: SizedBox(
                      width: 60,
                      height: 34,
                      child: LiveImage(
                        repository: AppScope.of(context).repository,
                        source: channel.source,
                        kind: room.cover.isNotEmpty
                            ? 'live'
                            : room.logo.isNotEmpty
                            ? 'icon'
                            : 'avatar',
                        url: image.toString(),
                        cacheWidth:
                            (60 * MediaQuery.devicePixelRatioOf(context))
                                .ceil(),
                        excludeFromSemantics: true,
                        placeholder: const ColoredBox(
                          color: Colors.white10,
                          child: Icon(
                            Icons.live_tv_outlined,
                            color: Colors.white54,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        alias ?? room.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: playing ? onSelection : colors.onSurface,
                          fontWeight: playing
                              ? FontWeight.w600
                              : FontWeight.w500,
                          fontSize: 15,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: pictorial && playing
                              ? onSelection
                              : colors.onSurfaceVariant,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                if (playing) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.graphic_eq_rounded, size: 20, color: onSelection),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return pictorial
        ? FocusRing(radius: radius, scale: 1, offset: 0, child: row)
        : row;
  }
}
