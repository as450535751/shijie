import 'package:flutter/material.dart';

import 'live_library.dart';

Future<LiveChannel?> showLiveChannelSwitcher(
  BuildContext context, {
  required Map<String, List<LiveChannel>> groups,
  required String playingKey,
}) => showModalBottomSheet<LiveChannel>(
  context: context,
  isScrollControlled: true,
  backgroundColor: Colors.transparent,
  builder: (_) => _LiveChannelSwitcher(
    groups: groups,
    playingKey: playingKey,
  ),
);

class _LiveChannelSwitcher extends StatefulWidget {
  const _LiveChannelSwitcher({
    required this.groups,
    required this.playingKey,
  });

  final Map<String, List<LiveChannel>> groups;
  final String playingKey;

  @override
  State<_LiveChannelSwitcher> createState() => _LiveChannelSwitcherState();
}

class _LiveChannelSwitcherState extends State<_LiveChannelSwitcher> {
  late String _group = widget.groups.keys.first;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final channels = widget.groups[_group] ?? const <LiveChannel>[];
    return SafeArea(
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .72,
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '切换频道',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 6,
                children: [
                  for (final entry in widget.groups.entries)
                    ChoiceChip(
                      label: Text('${entry.key} (${entry.value.length})'),
                      selected: _group == entry.key,
                      onSelected: (_) => setState(() => _group = entry.key),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: channels.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: Text('这个分组没有频道')),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: channels.length,
                      itemBuilder: (context, index) {
                        final channel = channels[index];
                        final playing = channel.key == widget.playingKey;
                        return ListTile(
                          dense: true,
                          selected: playing,
                          leading: Text(
                            '${index + 1}',
                            style: TextStyle(
                              color: playing
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                              fontWeight: playing
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          title: Text(
                            channel.room.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              channel.sourceName,
                              if (channel.room.liveStatus == false) '未开播',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: playing
                              ? Icon(
                                  Icons.graphic_eq_rounded,
                                  color: colors.primary,
                                )
                              : null,
                          onTap: () => Navigator.pop(context, channel),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
