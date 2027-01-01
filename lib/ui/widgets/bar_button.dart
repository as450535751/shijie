import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../theme/tokens.dart' show Radii;
import 'focus_ring.dart';
import 'library_layout.dart';

class BarButton extends StatelessWidget {
  const BarButton({
    super.key,
    required this.icon,
    this.flipIcon = false,
    this.customIcon,
    required this.tooltip,
    required this.onPressed,
  });
  final IconData icon;
  final bool flipIcon;
  final Widget? customIcon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final television = AppScope.of(context).television;
    final adaptive = LibraryLayout.adaptive(context);
    final target = adaptive
        ? LibraryLayout.target(context)
        : television
        ? const Size.square(40)
        : null;
    return FocusRing(
      radius: pictorial
          ? PictorialTheme.controlRadius
          : isle
          ? Radii.sm
          : Radii.pill,
      offset: isle || pictorial ? 0 : 3,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon:
            customIcon ??
            Transform.flip(
              flipX: flipIcon,
              child: Icon(
                icon,
                size: isle
                    ? 24
                    : television
                    ? 20
                    : 22,
              ),
            ),
        style: IconButton.styleFrom(
          fixedSize: target,
          minimumSize: target,
          tapTargetSize: adaptive ? MaterialTapTargetSize.shrinkWrap : null,
          side: (isle || pictorial) && television ? BorderSide.none : null,
          backgroundColor: television ? colors.surfaceContainerHigh : null,
          overlayColor: IsleTheme.overlayInk(theme),
          foregroundColor: isle || pictorial
              ? colors.primary
              : television
              ? colors.onSurface
              : colors.onSurfaceVariant,
        ),
      ),
    );
  }
}
