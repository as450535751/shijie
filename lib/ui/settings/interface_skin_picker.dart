import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../mine/mine_entry.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../widgets/focus_ring.dart';
import '../widgets/isle_controls.dart';
import '../widgets/page_header.dart';

String interfaceSkinLabel(InterfaceSkin skin) => switch (skin) {
  InterfaceSkin.classic => tr('经典'),
  InterfaceSkin.glass => tr('毛玻璃'),
  InterfaceSkin.isle => tr('晴屿'),
  InterfaceSkin.pictorial => tr('画报'),
};

class InterfaceSkinPicker extends StatefulWidget {
  const InterfaceSkinPicker({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  final InterfaceSkin selected;
  final ValueChanged<InterfaceSkin> onChanged;

  @override
  State<InterfaceSkinPicker> createState() => _InterfaceSkinPickerState();
}

class _InterfaceSkinPickerState extends State<InterfaceSkinPicker> {
  (Color, Brightness, bool, bool)? _themeKey;
  late Map<InterfaceSkin, ThemeData> _themes;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = Theme.of(context);
    final operation = OperationSkin.of(theme);
    final seed = operation.seed ?? theme.colorScheme.primary;
    final key = (
      seed,
      theme.brightness,
      operation.television,
      operation.pureBlack,
    );
    if (_themeKey == key) return;
    _themeKey = key;
    _themes = {
      for (final skin in InterfaceSkin.values)
        skin: AppTheme.build(
          seed,
          theme.brightness,
          television: operation.television,
          pureBlack: operation.pureBlack,
          skin: skin,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final fontSize = OperationSkin.of(Theme.of(context)).television
        ? 17.0
        : 14.0;
    return Padding(
      padding: const EdgeInsets.all(14),
      child: KeyboardControls(
        child: LayoutBuilder(
          builder: (context, constraints) {
            const spacing = 8.0;
            const skins = InterfaceSkin.values;
            final labelSize = MediaQuery.textScalerOf(context).scale(fontSize);
            final minWidth = math.max(
              70.0,
              labelSize * (englishActive ? 6.5 : 3.5) + 8,
            );
            final width = constraints.maxWidth;
            final capacity = (width + spacing) / (minWidth + spacing);
            final columns = capacity >= skins.length
                ? skins.length
                : capacity >= 2
                ? 2
                : 1;
            final choiceWidth = (width - spacing * (columns - 1)) / columns;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: [
                for (final skin in skins)
                  SizedBox(
                    width: choiceWidth,
                    child: _SkinChoice(
                      skin: skin,
                      previewTheme: _themes[skin]!,
                      fontSize: fontSize,
                      selected: widget.selected == skin,
                      horizontal: columns == 1 && width >= minWidth,
                      onTap: () => widget.onChanged(skin),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SkinChoice extends StatelessWidget {
  const _SkinChoice({
    required this.skin,
    required this.previewTheme,
    required this.fontSize,
    required this.selected,
    required this.horizontal,
    required this.onTap,
  });

  final InterfaceSkin skin;
  final ThemeData previewTheme;
  final double fontSize;
  final bool selected;
  final bool horizontal;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = interfaceSkinLabel(skin);
    final radius = BorderRadius.circular(
      skin == InterfaceSkin.pictorial ? 6 : IsleTheme.thumbnailRadius,
    );
    final sample = Container(
      constraints: BoxConstraints(maxWidth: horizontal ? 74 : 124),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: selected ? colors.primary : colors.outlineVariant,
          width: selected ? 2.5 : 1,
        ),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: AspectRatio(
          aspectRatio: 3 / 4,
          child: RepaintBoundary(
            child: IgnorePointer(
              child: ExcludeFocus(
                child: MediaQuery.withNoTextScaling(
                  child: Theme(data: previewTheme, child: const _SkinPreview()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final name = Text(
      label,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: fontSize,
        color: selected ? colors.primary : colors.onSurface,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
    );
    final indicator = Container(
      width: 19,
      height: 19,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? colors.primary : Colors.transparent,
        border: selected ? null : Border.all(color: colors.outline, width: 1.5),
      ),
      child: selected
          ? Icon(Icons.check_rounded, size: 14, color: colors.onPrimary)
          : null,
    );
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: FocusRing(
        radius: 12,
        scale: 1,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: horizontal
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    spacing: 8,
                    children: [
                      Flexible(child: sample),
                      Expanded(flex: 2, child: name),
                      indicator,
                    ],
                  )
                : Column(spacing: 7, children: [sample, name, indicator]),
          ),
        ),
      ),
    );
  }
}

class _SkinPreview extends StatelessWidget {
  const _SkinPreview();

  static void _inert() {}

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return Material(
      animationDuration: Duration.zero,
      color: isle
          ? theme.colorScheme.surfaceContainerLowest
          : theme.scaffoldBackgroundColor,
      child: OperationBackdrop(
        child: FittedBox(
          child: SizedBox(
            width: 276,
            child: isle ? _isle(theme) : _entries(theme),
          ),
        ),
      ),
    );
  }

  Widget _entries(ThemeData theme) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageHeader(title: tr('我的')),
      if (OperationSkin.isPictorial(theme))
        Divider(
          height: 2,
          thickness: 2,
          indent: 19,
          endIndent: 19,
          color: theme.colorScheme.primary,
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            _accountCard(),
            ...mineServiceEntries(
              onSearch: _inert,
              onModules: _inert,
              onNetdisk: _inert,
              onTvbox: _inert,
            ),
          ],
        ),
      ),
    ],
  );

  Widget _isle(ThemeData theme) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: IsleTheme.pageInset,
      vertical: 12,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(tr('我的'), style: theme.textTheme.headlineLarge),
        const SizedBox(height: 12),
        _accountCard(),
        IsleGroupHeading(tr('我的片库'), top: 25),
        mineGroup(
          mineLibraryTiles(
            onSearch: _inert,
            onFollow: _inert,
            onHistory: _inert,
          ),
        ),
      ],
    ),
  );

  Widget _accountCard() =>
      MineAccountCard(name: tr('用户'), subtitle: tr('切换用户'), onTap: _inert);
}
