import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/operation_skin.dart';
import '../widgets/app_logo.dart';
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';

GroupCard mineGroup(List<Widget> tiles) => GroupCard(
  children: [
    for (final (i, tile) in tiles.indexed) ...[
      if (i > 0) const PanelDivider(indent: 55),
      tile,
    ],
  ],
);

List<Widget> mineLibraryTiles({
  required VoidCallback onSearch,
  required VoidCallback onFollow,
  required VoidCallback onHistory,
  String? searchHint,
  int? followCount,
  int? historyCount,
}) => [
  SettingsTile(
    icon: Icons.search_rounded,
    iconColor: const Color(0xFF2999ED),
    title: tr('搜索'),
    value: searchHint,
    onTap: onSearch,
  ),
  SettingsTile(
    icon: Icons.bookmark_border_rounded,
    iconColor: const Color(0xFFFF6C4E),
    title: tr('追剧'),
    value: followCount == null ? null : tr('{0} 部', [followCount]),
    onTap: onFollow,
  ),
  SettingsTile(
    icon: Icons.history_rounded,
    iconColor: const Color(0xFF2999ED),
    title: tr('历史'),
    value: historyCount == null ? null : tr('{0} 部', [historyCount]),
    onTap: onHistory,
  ),
];

List<Widget> mineServiceEntries({
  required VoidCallback onSearch,
  required VoidCallback onNetdisk,
  required VoidCallback onTvbox,
  VoidCallback? onModules,
}) => [
  MineEntry(icon: Icons.search, title: tr('搜索'), onTap: onSearch),
  if (onModules != null)
    MineEntry(
      icon: Icons.extension_outlined,
      title: tr('模块'),
      onTap: onModules,
    ),
  MineEntry(icon: Icons.cloud_done_outlined, title: tr('网盘'), onTap: onNetdisk),
  MineEntry(icon: Icons.rss_feed_rounded, title: tr('订阅'), onTap: onTvbox),
];

class MineAccountCard extends StatelessWidget {
  const MineAccountCard({
    super.key,
    required this.name,
    required this.subtitle,
    required this.onTap,
  });

  final String name;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GroupCard(
      children: [
        TileFocus(
          builder: (node) => ListTile(
            focusNode: node,
            minTileHeight: 98,
            horizontalTitleGap: 15,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 19,
              vertical: 8,
            ),
            leading: const AppLogo(size: 52),
            title: Text(
              name,
              style: theme.textTheme.titleLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(subtitle, style: theme.textTheme.bodySmall),
            trailing: Icon(
              Icons.chevron_right_rounded,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            onTap: onTap,
          ),
        ),
      ],
    );
  }
}

class MineEntry extends StatelessWidget {
  const MineEntry({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (OperationSkin.isPictorial(theme)) {
      return GroupCard(
        children: [SettingsTile(icon: icon, title: title, onTap: onTap)],
      );
    }
    return FocusRing(
      radius: 20,
      child: OperationSurface(
        grouped: true,
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 60,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: 14,
                children: [
                  if (OperationSkin.isFrosted(theme))
                    FrostedIcon(icon)
                  else
                    Icon(icon, size: 22, color: colors.onSurfaceVariant),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
