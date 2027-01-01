import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import 'focus_ring.dart';

class IsleGroupHeading extends StatelessWidget {
  const IsleGroupHeading(this.label, {super.key, this.top = 19});

  final String label;
  final double top;

  @override
  Widget build(BuildContext context) {
    final tv = AppScope.of(context).television;
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    return Semantics(
      header: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(pictorial ? 0 : 12, top, 0, 8),
        child: Text(
          label,
          style: pictorial
              ? theme.appBarTheme.titleTextStyle?.copyWith(
                  fontSize: tv ? 21 : 18,
                  height: 1.25,
                )
              : TextStyle(
                  fontSize: tv ? 21 : 13,
                  height: tv ? 1.25 : 18 / 13,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
        ),
      ),
    );
  }
}

class IsleTileIcon extends StatelessWidget {
  const IsleTileIcon(this.icon, {super.key, this.color, this.enabled = true});

  final IconData icon;
  final Color? color;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final tv = AppScope.of(context).television;
    final colors = Theme.of(context).colorScheme;
    final fill = color ?? colors.primaryFixed;
    return Container(
      width: tv ? 36 : 29,
      height: tv ? 36 : 29,
      decoration: BoxDecoration(
        color: enabled ? fill : fill.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(tv ? 9 : 7),
      ),
      child: Icon(
        icon,
        size: tv ? 24 : 19,
        color: color == null ? colors.onPrimaryFixed : Colors.white,
      ),
    );
  }
}

class IsleChoiceLabel extends StatelessWidget {
  const IsleChoiceLabel(
    this.label, {
    super.key,
    required this.selected,
    this.style,
    this.checkColor,
    this.maxLines,
  });

  static const checkSize = 18.0;

  final String label;
  final bool selected;
  final TextStyle? style;
  final Color? checkColor;
  final int? maxLines;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: checkSize),
    child: Stack(
      alignment: Alignment.center,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: checkSize),
          child: Align(
            heightFactor: 1,
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: style,
              maxLines: maxLines,
              overflow: maxLines == null ? null : TextOverflow.ellipsis,
            ),
          ),
        ),
        if (selected)
          PositionedDirectional(
            end: 0,
            child: Icon(
              Icons.check_rounded,
              size: checkSize,
              color: checkColor,
            ),
          ),
      ],
    ),
  );
}

class IsleTile extends StatelessWidget {
  const IsleTile({
    super.key,
    required this.title,
    this.icon,
    this.color,
    this.subtitle,
    this.value,
    this.onTap,
    this.enabled = true,
    this.toggled,
    this.trailing,
    this.minHeight,
    this.player = false,
    this.showTopDivider = true,
  });

  final String title;
  final IconData? icon;
  final Color? color;
  final String? subtitle;
  final String? value;
  final VoidCallback? onTap;
  final bool enabled;
  final bool? toggled;
  final Widget? trailing;
  final double? minHeight;
  final bool player;
  final bool showTopDivider;

  @override
  Widget build(BuildContext context) {
    final tv = AppScope.of(context).television;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final secondary = enabled ? colors.onSurfaceVariant : theme.disabledColor;
    final small = TextStyle(
      fontSize: tv ? 17 : 13,
      height: 1.35,
      color: secondary,
    );
    return Semantics(
      enabled: enabled,
      toggled: toggled,
      button: toggled == null && onTap != null,
      child: TileFocus(
        builder: (focus) => InkWell(
          focusNode: focus,
          onTap: enabled ? onTap : null,
          hoverColor: IsleTheme.tileHover(theme),
          child: Container(
            constraints: BoxConstraints(
              minHeight: (minHeight ?? 53).clamp(
                tv ? 62.0 : 44.0,
                double.infinity,
              ),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: player ? 4 : 15,
              vertical: 7,
            ),
            decoration: player && showTopDivider
                ? BoxDecoration(
                    border: Border(
                      top: BorderSide(color: colors.outlineVariant, width: .7),
                    ),
                  )
                : null,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final inline =
                    constraints.maxWidth >= 290 &&
                    MediaQuery.textScalerOf(context).scale(16) <= 21;
                return Row(
                  spacing: 11,
                  children: [
                    if (icon != null)
                      IsleTileIcon(icon!, color: color, enabled: enabled),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: tv
                                  ? 21
                                  : player
                                  ? 15
                                  : 16,
                              height: 1.35,
                              color: enabled
                                  ? colors.onSurface
                                  : theme.disabledColor,
                            ),
                          ),
                          if (subtitle != null) Text(subtitle!, style: small),
                          if (!inline && value != null)
                            Text(value!, style: small),
                        ],
                      ),
                    ),
                    if (inline && value != null)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth * .42,
                        ),
                        child: Text(
                          value!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: small.copyWith(fontSize: tv ? 17 : 15),
                        ),
                      ),
                    if (toggled case final checked?)
                      _SwitchMark(value: checked, enabled: enabled)
                    else if (trailing != null)
                      trailing!
                    else if (onTap != null)
                      Icon(
                        Icons.chevron_right_rounded,
                        color: secondary,
                        size: tv ? 24 : 18,
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _SwitchMark extends StatelessWidget {
  const _SwitchMark({required this.value, required this.enabled});
  final bool value;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.of(context, Motion.short);
    return AnimatedContainer(
      duration: duration,
      width: 49,
      height: 29,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(17),
        color: IsleTheme.switchTrack(value, enabled: enabled),
      ),
      child: AnimatedAlign(
        duration: duration,
        curve: Motion.standard,
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: const DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white,
            boxShadow: [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 4,
                offset: Offset(0, 1),
              ),
            ],
          ),
          child: SizedBox.square(dimension: 25),
        ),
      ),
    );
  }
}
