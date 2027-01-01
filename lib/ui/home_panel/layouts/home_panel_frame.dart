import 'package:flutter/material.dart';

import '../../../home_panel_preferences.dart';
import '../../theme/app_theme.dart';
import '../../theme/isle_theme.dart';
import '../../theme/operation_skin.dart';
import '../../theme/pictorial_theme.dart';
import '../../theme/tokens.dart' show Radii;

class HomePanelFrame extends StatelessWidget {
  const HomePanelFrame({super.key, required this.style, required this.child});

  final HomePanelStyle style;
  final Widget child;

  static EdgeInsets paddingFor(HomePanelStyle style, double width) {
    if (style == HomePanelStyle.plain) return EdgeInsets.zero;
    if (width < 340) return const EdgeInsets.all(8);
    return EdgeInsets.symmetric(
      horizontal: width >= 600 ? 16 : 12,
      vertical: 12,
    );
  }

  static final _cinemaThemes = Expando<ThemeData>();

  static ThemeData _cinemaTheme(ThemeData theme) {
    if (theme.brightness == Brightness.dark) return theme;
    final skin = OperationSkin.of(theme);
    return _cinemaThemes[theme] ??= AppTheme.build(
      skin.seed ?? theme.colorScheme.primary,
      Brightness.dark,
      television: skin.television,
      pureBlack: skin.pureBlack,
      skin: skin.skin,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (style == HomePanelStyle.plain) return child;
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = BorderRadius.circular(
      pictorial
          ? PictorialTheme.groupRadius
          : OperationSkin.isIsle(theme)
          ? IsleTheme.groupRadius
          : Radii.lg,
    );
    final body = LayoutBuilder(
      builder: (context, constraints) => Padding(
        padding: paddingFor(style, constraints.maxWidth),
        child: child,
      ),
    );
    if (pictorial) {
      final cinema = style == HomePanelStyle.cinema;
      final local = cinema ? _cinemaTheme(theme) : theme;
      final colors = local.colorScheme;
      return Theme(
        data: local,
        child: OperationSurface(
          color: cinema ? colors.surface : colors.surfaceContainer,
          borderRadius: radius,
          grouped: true,
          side: BorderSide(
            color: MediaQuery.highContrastOf(context)
                ? colors.outline
                : colors.outlineVariant,
          ),
          child: body,
        ),
      );
    }
    if (style == HomePanelStyle.surface) {
      return OperationSurface(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: radius,
        grouped: true,
        child: body,
      );
    }
    final dark = _cinemaTheme(theme);
    final colors = dark.colorScheme;
    return Theme(
      data: dark,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(
                colors.primary.withValues(alpha: .09),
                colors.surfaceContainer,
              ),
              colors.surfaceDim,
            ],
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: body,
        ),
      ),
    );
  }
}
