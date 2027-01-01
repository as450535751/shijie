import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';

IconData episodeLayoutIcon(bool singleColumn) =>
    singleColumn ? Icons.grid_view_rounded : Icons.view_list_rounded;

String episodeLayoutTooltip(bool singleColumn) =>
    singleColumn ? tr('切换为网格') : tr('切换为列表');

class EpisodeLayoutButton extends StatelessWidget {
  const EpisodeLayoutButton({
    super.key,
    required this.singleColumn,
    required this.onPressed,
  });

  final bool singleColumn;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return IconButton(
      onPressed: onPressed,
      tooltip: episodeLayoutTooltip(singleColumn),
      color: isle ? theme.colorScheme.primary : null,
      style: IsleTheme.iconOverlay(context),
      icon: Icon(
        isle
            ? singleColumn
                  ? Icons.grid_view_outlined
                  : Icons.view_list_outlined
            : episodeLayoutIcon(singleColumn),
      ),
    );
  }
}
