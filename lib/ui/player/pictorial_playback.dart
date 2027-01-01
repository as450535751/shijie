import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/pictorial_theme.dart';

const pictorialTopShade = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  stops: [0, .7, 1],
  colors: [Color(0xEB100E0D), Color(0xDA0C0B0A), Color(0x000C0B0A)],
);

const pictorialBottomShade = LinearGradient(
  begin: Alignment.bottomCenter,
  end: Alignment.topCenter,
  stops: [0, .72, 1],
  colors: [Color(0xF0100E0D), Color(0xDA0C0B0A), Color(0x000C0B0A)],
);

class PictorialDownloadActions extends StatelessWidget {
  const PictorialDownloadActions({
    super.key,
    required this.allSelected,
    required this.onCancel,
    required this.onToggleAll,
    required this.onDownload,
    this.selectedCount,
  });

  final bool allSelected;
  final VoidCallback onCancel;
  final VoidCallback onToggleAll;
  final VoidCallback? onDownload;
  final int? selectedCount;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final count = selectedCount;
      final font = MediaQuery.textScalerOf(context).scale(14);
      final room = bounds.maxWidth - 3 * (kMinInteractiveDimension + 4);
      final compact = room < 24 + font * (count == null ? 6 : 18);
      return Row(
        spacing: 4,
        children: [
          if (count != null)
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: room < 7 * font
                    ? Text(
                        '$count',
                        semanticsLabel: tr('已选 {0} 集', [count]),
                        style: PictorialTheme.number(
                          DefaultTextStyle.of(context).style,
                        ),
                      )
                    : Text(tr('已选 {0} 集', [count]), maxLines: 1),
              ),
            ),
          IconButton(
            tooltip: tr('取消'),
            onPressed: onCancel,
            icon: const Icon(Icons.close_rounded),
          ),
          IconButton(
            tooltip: allSelected ? tr('取消全选') : tr('全选'),
            onPressed: onToggleAll,
            icon: Icon(
              allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
            ),
          ),
          if (count == null) const Spacer(),
          if (compact)
            IconButton.filled(
              tooltip: tr('下载'),
              onPressed: onDownload,
              icon: const Icon(Icons.download_rounded),
            )
          else
            FilledButton.icon(
              onPressed: onDownload,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: Text(tr('下载')),
            ),
        ],
      );
    },
  );
}

class PictorialPlaybackOptions<T> extends StatelessWidget {
  const PictorialPlaybackOptions({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelected,
    this.header,
  });

  final List<T> values;
  final T? selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  final String? header;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header case final title?)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(title, style: theme.textTheme.bodySmall),
            ),
          for (final value in values)
            Semantics(
              selected: value == selected,
              child: TextButton(
                onPressed: () => onSelected(value),
                style: TextButton.styleFrom(
                  minimumSize: PictorialTheme.touchTarget,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 8,
                  ),
                  foregroundColor: value == selected
                      ? colors.onPrimaryContainer
                      : colors.onSurface,
                  backgroundColor: value == selected
                      ? colors.primaryContainer
                      : null,
                ),
                child: Row(
                  spacing: 4,
                  children: [
                    SizedBox(
                      width: 16,
                      child: value == selected
                          ? const Icon(Icons.check_rounded, size: 16)
                          : null,
                    ),
                    Expanded(child: Text(label(value))),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
