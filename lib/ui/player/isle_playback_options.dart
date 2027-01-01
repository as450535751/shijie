import 'package:flutter/material.dart';

import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../widgets/isle_controls.dart';

ButtonStyle islePlayerIconStyle(ColorScheme colors) => IconButton.styleFrom(
  backgroundColor: colors.surfaceContainerHigh,
  foregroundColor: colors.onSurfaceVariant,
  shape: RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(IsleTheme.thumbnailRadius),
  ),
);

class IslePlaybackChoice extends StatelessWidget {
  const IslePlaybackChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback? onPressed;
  final Widget? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tv = OperationSkin.of(theme).television;
    final (selection, onSelection) = IsleTheme.selectedControl(colors);
    return Semantics(
      selected: selected,
      child: TextButton.icon(
        onPressed: onPressed,
        icon: icon,
        label: Text(label, textAlign: TextAlign.center),
        style: TextButton.styleFrom(
          minimumSize: tv ? IsleTheme.televisionTarget : IsleTheme.touchTarget,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: EdgeInsets.symmetric(
            horizontal: icon == null ? 8 : 12,
            vertical: 8,
          ),
          backgroundColor: selected ? selection : colors.surfaceContainerHigh,
          foregroundColor: selected ? onSelection : colors.onSurface,
          overlayColor: IsleTheme.overlayInk(theme),
          disabledBackgroundColor: colors.surfaceContainerHigh.withValues(
            alpha: .5,
          ),
          textStyle: TextStyle(
            fontSize: tv ? 18 : 14,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(IsleTheme.thumbnailRadius),
          ),
        ),
      ),
    );
  }
}

class IslePlaybackOptions<T> extends StatelessWidget {
  const IslePlaybackOptions({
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
    final target = OperationSkin.of(theme).television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
    final radius = BorderRadius.circular(9);
    return SingleChildScrollView(
      primary: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header case final title?)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ),
          for (final value in values)
            Semantics(
              selected: value == selected,
              button: true,
              child: Material(
                color: value == selected
                    ? colors.primaryContainer
                    : Colors.transparent,
                borderRadius: radius,
                child: InkWell(
                  autofocus: value == selected,
                  borderRadius: radius,
                  onTap: () => onSelected(value),
                  child: Container(
                    constraints: BoxConstraints(
                      minHeight: target.height,
                      minWidth: target.width,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 6,
                    ),
                    child: IsleChoiceLabel(
                      label(value),
                      selected: value == selected,
                      checkColor: colors.onPrimaryContainer,
                      style: TextStyle(
                        fontSize: 14,
                        color: value == selected
                            ? colors.onPrimaryContainer
                            : colors.onSurface,
                        fontWeight: value == selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
