import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../theme/tokens.dart' show Radii;
import '../widgets/focus_ring.dart';
import '../widgets/group_card.dart';
import '../widgets/isle_controls.dart';

bool settingsSplit(BuildContext context) =>
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone => false,
      FormFactor.television => true,
      FormFactor.pad ||
      FormFactor.window => MediaQuery.sizeOf(context).width >= 840,
    };

Future<void> saveSetting(
  BuildContext context,
  Future<void> Function() change,
) => change().catchError((Object failure) {
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$failure')));
  }
});

Future<T?> showOptionDialog<T>(
  BuildContext context, {
  required String title,
  required Map<T, String> options,
  required T? selected,
  String? subtitle,
  bool centerOptions = false,
}) => showDialog<T>(
  context: context,
  builder: (context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final glass = OperationSkin.isFrosted(theme);
    final center = isle && centerOptions;
    final children = [
      if (subtitle != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(subtitle),
        ),
      for (final option in options.entries)
        TileFocus(
          builder: (focusNode) => ListTile(
            focusNode: focusNode,
            minTileHeight: isle || OperationSkin.isPictorial(theme)
                ? (AppScope.of(context).television ? 62 : 53)
                : null,
            selectedTileColor: isle
                ? theme.colorScheme.primaryContainer
                : glass
                ? FrostedTheme.control(theme.colorScheme, selected: true)
                : null,
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            autofocus: option.key == selected,
            selected: option.key == selected,
            title: center
                ? IsleChoiceLabel(
                    option.value,
                    selected: option.key == selected,
                  )
                : Text(option.value),
            trailing: !center && option.key == selected
                ? const Icon(Icons.check_rounded)
                : null,
            onTap: () => Navigator.pop(context, option.key),
          ),
        ),
    ];
    if (glass) {
      return Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: FrostedTheme.panelRadius,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: FrostedSurface(
            borderRadius: FrostedTheme.panelRadius,
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
                    child: Semantics(
                      header: true,
                      child: Text(title, style: theme.textTheme.titleLarge),
                    ),
                  ),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      );
    }
    return SimpleDialog(
      backgroundColor: isle ? theme.colorScheme.surfaceContainer : null,
      shape: isle
          ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))
          : null,
      title: Text(title),
      children: children,
    );
  },
);

class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => GroupCard(
    children: [
      for (final (index, child) in children.indexed) ...[
        if (index > 0) const PanelDivider(),
        child,
      ],
    ],
  );
}

class SwitchTile extends StatelessWidget {
  const SwitchTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.player = false,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final bool player;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (OperationSkin.isIsle(theme)) {
      return IsleTile(
        icon: icon,
        color: iconColor,
        title: title,
        subtitle: subtitle,
        toggled: value,
        player: player,
        enabled: onChanged != null,
        onTap: onChanged == null ? null : () => onChanged!(!value),
      );
    }
    if (player) {
      return SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        value: value,
        onChanged: onChanged,
      );
    }
    final pictorial = OperationSkin.isPictorial(theme);
    return TileFocus(
      builder: (focusNode) => SwitchListTile(
        focusNode: focusNode,
        secondary: OperationSkin.isFrosted(theme) && icon != null
            ? FrostedIcon(icon!, enabled: onChanged != null)
            : pictorial && icon != null
            ? Icon(
                icon,
                size: 22,
                color: onChanged == null
                    ? theme.disabledColor
                    : theme.colorScheme.primary,
              )
            : null,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        minTileHeight: 58,
        title: Text(title, style: const TextStyle(fontSize: 16)),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle!,
                style: TextStyle(
                  fontSize: pictorial ? 13 : 12,
                  height: 1.4,
                  color: pictorial && onChanged == null
                      ? theme.disabledColor
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}

class ValueTile<T> extends StatelessWidget {
  const ValueTile({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    required this.options,
    required this.value,
    required this.onChanged,
    this.centerOptions = false,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T>? onChanged;
  final bool centerOptions;

  Future<void> _choose(BuildContext context) async {
    final selection = await showOptionDialog<T>(
      context,
      title: title,
      options: options,
      selected: value,
      centerOptions: centerOptions,
    );
    if (selection != null && selection != value) onChanged?.call(selection);
  }

  @override
  Widget build(BuildContext context) {
    final label = options[value];
    final enabled = onChanged != null;
    final onTap = enabled ? () => _choose(context) : null;
    final theme = Theme.of(context);
    if (OperationSkin.isIsle(theme)) {
      return IsleTile(
        icon: icon,
        color: iconColor,
        title: title,
        subtitle: subtitle,
        value: label,
        enabled: enabled,
        onTap: onTap,
      );
    }
    final pictorial = OperationSkin.isPictorial(theme);
    final glass = OperationSkin.isFrosted(theme);
    if (pictorial || !settingsSplit(context)) {
      return SettingsTile(
        icon: glass || pictorial ? icon : null,
        title: title,
        subtitle: subtitle,
        value: label,
        enabled: enabled,
        onTap: onTap,
      );
    }
    final colors = theme.colorScheme;
    return SettingsTile(
      icon: glass ? icon : null,
      title: title,
      subtitle: subtitle,
      enabled: enabled,
      onTap: onTap,
      trailing: label == null
          ? null
          : Container(
              height: 34,
              padding: const EdgeInsets.fromLTRB(14, 0, 10, 0),
              decoration: BoxDecoration(
                color: glass ? FrostedTheme.control(colors) : null,
                border: glass
                    ? Border.fromBorderSide(FrostedTheme.edge(colors))
                    : Border.all(
                        color: enabled ? colors.outline : colors.outlineVariant,
                      ),
                borderRadius: BorderRadius.circular(glass ? 12 : 8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  Text(
                    label,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: enabled
                          ? colors.onSurface
                          : colors.onSurface.withValues(alpha: 0.38),
                    ),
                  ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 18,
                    color: enabled
                        ? colors.onSurface
                        : colors.onSurface.withValues(alpha: 0.38),
                  ),
                ],
              ),
            ),
    );
  }
}

class SettingsGroupItem extends StatelessWidget {
  const SettingsGroupItem({
    super.key,
    required this.label,
    this.icon,
    this.height = 48,
    required this.selected,
    required this.focusNode,
    required this.autofocus,
    required this.onTap,
    required this.onFocus,
  });
  final String label;
  final IconData? icon;
  final double height;
  final bool selected;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onTap;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final glass = OperationSkin.isFrosted(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = isle || pictorial;
    final television = AppScope.of(context).television;
    final item = FocusPill(
      focusNode: focusNode,
      selected: selected,
      textStyle: theme.textTheme.titleSmall?.copyWith(
        fontSize: isle ? 16 : 15,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: theme.colorScheme.onSurface,
      ),
      child: InkWell(
        focusNode: focusNode,
        autofocus: autofocus,
        focusColor: television ? Colors.transparent : null,
        onTap: onTap,
        onFocusChange: (focused) {
          if (focused) onFocus?.call();
        },
        child: Container(
          height: adaptive ? null : height,
          constraints: adaptive ? BoxConstraints(minHeight: height) : null,
          padding: EdgeInsets.symmetric(
            horizontal: adaptive ? 12 : 20,
            vertical: adaptive ? 6 : 0,
          ),
          alignment: Alignment.centerLeft,
          child: (adaptive || glass) && icon != null
              ? Row(
                  spacing: 11,
                  children: [
                    if (isle)
                      IsleTileIcon(icon!, color: const Color(0xFF1678F6))
                    else
                      Icon(
                        icon,
                        size: 21,
                        color: pictorial && selected
                            ? theme.colorScheme.onPrimaryContainer
                            : null,
                      ),
                    Expanded(child: Text(label)),
                    if (selected)
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                  ],
                )
              : Text(label),
        ),
      ),
    );
    return Semantics(
      selected: selected,
      child: television
          ? item
          : FocusRing(
              radius: pictorial
                  ? PictorialTheme.controlRadius
                  : isle
                  ? Radii.sm
                  : height / 2,
              scale: 1,
              child: item,
            ),
    );
  }
}
