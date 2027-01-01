import 'package:flutter/material.dart';

import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../theme/tokens.dart' show Radii;
import 'focus_ring.dart';
import 'isle_controls.dart';

class GroupCard extends StatefulWidget {
  const GroupCard({super.key, required this.children, this.spacing = 0});
  final List<Widget> children;
  final double spacing;

  @override
  State<GroupCard> createState() => _GroupCardState();
}

class _GroupCardState extends State<GroupCard> {
  final _content = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final radius = BorderRadius.circular(
      pictorial
          ? PictorialTheme.groupRadius
          : OperationSkin.isIsle(theme)
          ? IsleTheme.groupRadius
          : 18,
    );
    final content = Column(
      key: _content,
      spacing: widget.spacing,
      children: widget.children,
    );
    return OperationSurface(
      color: theme.colorScheme.surfaceContainer,
      borderRadius: radius,
      side: pictorial
          ? BorderSide(
              color: MediaQuery.highContrastOf(context)
                  ? theme.colorScheme.outline
                  : theme.colorScheme.outlineVariant,
            )
          : BorderSide.none,
      frostedRadius: FrostedTheme.panelRadius,
      grouped: true,
      child: content,
    );
  }
}

class PanelDivider extends StatelessWidget {
  const PanelDivider({super.key, this.indent = 16});
  final double indent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (OperationSkin.isFrosted(theme)) {
      return Divider(height: 1, indent: indent, endIndent: 16, thickness: .75);
    }
    if (OperationSkin.isPictorial(theme)) {
      return const Divider(height: 1, indent: 14, endIndent: 14);
    }
    if (!OperationSkin.isIsle(theme)) {
      return const Divider(height: 1, indent: 16, endIndent: 16);
    }
    return Divider(
      color: theme.colorScheme.outlineVariant,
      height: 1,
      thickness: 1 / MediaQuery.devicePixelRatioOf(context),
      indent: indent,
    );
  }
}

class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.value,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.minHeight,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;
  final double? minHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isle = OperationSkin.isIsle(theme);
    if (isle && (iconColor != null || trailing == null)) {
      return IsleTile(
        icon: icon,
        color: iconColor,
        title: title,
        subtitle: subtitle,
        value: value,
        onTap: onTap,
        enabled: enabled,
        trailing: trailing,
        minHeight: minHeight,
      );
    }
    final glass = OperationSkin.isFrosted(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = isle || pictorial;
    final secondary = adaptive && !enabled
        ? theme.disabledColor
        : colors.onSurfaceVariant;
    final stackValue =
        pictorial &&
        value != null &&
        trailing == null &&
        (MediaQuery.sizeOf(context).width < 360 ||
            MediaQuery.textScalerOf(context).scale(16) > 21);
    final description = stackValue ? [?subtitle, value!].join('\n') : subtitle;
    final valueStyle = theme.textTheme.bodyMedium?.copyWith(color: secondary);
    final height = minHeight ?? 58;
    final target = OperationSkin.of(theme).television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
    return TileFocus(
      builder: (focusNode) => ListTile(
        focusNode: focusNode,
        minTileHeight: adaptive && height < target.height
            ? target.height
            : height,
        contentPadding: const EdgeInsets.fromLTRB(14, 0, 12, 0),
        horizontalTitleGap: 14,
        minLeadingWidth: adaptive ? 24 : null,
        leading: icon == null
            ? null
            : glass
            ? FrostedIcon(icon!, enabled: enabled)
            : Icon(
                icon,
                size: 22,
                color: adaptive && enabled ? colors.primary : secondary,
              ),
        title: Text(title, style: const TextStyle(fontSize: 16)),
        subtitle: description == null
            ? null
            : Text(
                description,
                style: TextStyle(
                  fontSize: adaptive ? 13 : 12,
                  height: 1.4,
                  color: secondary,
                ),
              ),
        trailing:
            trailing ??
            ((value == null || stackValue) && onTap == null
                ? null
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      if (value case final value? when !stackValue)
                        if (adaptive)
                          Flexible(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    (MediaQuery.sizeOf(context).width * .36)
                                        .clamp(64, 180),
                              ),
                              child: Text(
                                value,
                                style: valueStyle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.end,
                              ),
                            ),
                          )
                        else
                          Text(value, style: valueStyle),
                      if (onTap != null)
                        Icon(Icons.chevron_right_rounded, color: secondary),
                    ],
                  )),
        onTap: onTap,
        enabled: enabled,
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({
    super.key,
    required this.title,
    this.action,
    this.onAction,
    this.padding = const EdgeInsets.fromLTRB(20, 12, 8, 0),
  });
  final String title;
  final String? action;
  final VoidCallback? onAction;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final target = OperationSkin.of(theme).television
        ? IsleTheme.televisionTarget
        : IsleTheme.touchTarget;
    return Padding(
      padding: padding,
      child: ConstrainedBox(
        constraints: isle || pictorial
            ? BoxConstraints(minHeight: action == null ? 40 : target.height)
            : const BoxConstraints.tightFor(height: 40),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: pictorial
                      ? PictorialTheme.heading(
                          theme.textTheme.titleLarge!,
                        ).copyWith(fontSize: 20)
                      : isle
                      ? theme.textTheme.titleLarge
                      : theme.textTheme.titleMedium?.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                ),
              ),
            ),
            if (action != null)
              FocusRing(
                radius: pictorial
                    ? PictorialTheme.controlRadius
                    : isle
                    ? Radii.sm
                    : Radii.pill,
                child: TextButton(onPressed: onAction, child: Text(action!)),
              ),
          ],
        ),
      ),
    );
  }
}
