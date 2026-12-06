import 'package:flutter/material.dart';

import '../../app_language.dart';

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
  Widget build(BuildContext context) => IconButton(
    onPressed: onPressed,
    tooltip: episodeLayoutTooltip(singleColumn),
    icon: Icon(episodeLayoutIcon(singleColumn)),
  );
}
