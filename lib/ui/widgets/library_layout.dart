import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';

class LibraryLayout extends InheritedWidget {
  LibraryLayout({
    super.key,
    required BuildContext context,
    required Widget child,
  }) : super(
         child: Theme(data: _theme(context), child: child),
       );

  static bool active(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LibraryLayout>() != null;

  static bool adaptive(BuildContext context) {
    if (active(context)) return true;
    final theme = Theme.of(context);
    return OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
  }

  static double inset(BuildContext context) => IsleTheme.contentInset(context);

  static Size target(BuildContext context) => AppScope.of(context).television
      ? IsleTheme.televisionTarget
      : IsleTheme.touchTarget;

  static double searchHeight(BuildContext context) => math.max(
    target(context).height,
    MediaQuery.textScalerOf(context).scale(16) * 1.5 + 12,
  );

  static double toolbarHeight(BuildContext context) => math.max(
    AppScope.formFactorOf(context) == FormFactor.phone ? kToolbarHeight : 48.0,
    searchHeight(context),
  );

  static double tabHeight(BuildContext context, double fontSize) =>
      1 +
      math.max(
        target(context).height,
        MediaQuery.textScalerOf(context).scale(fontSize) * 1.4 + 14,
      );

  static double tabPadding(BuildContext context) =>
      switch (AppScope.formFactorOf(context)) {
        FormFactor.phone => 12,
        FormFactor.television => 16,
        FormFactor.pad || FormFactor.window => 14,
      };

  static double gridTop(BuildContext context) =>
      AppScope.formFactorOf(context) == FormFactor.phone ? 4 : 8;

  static ThemeData _theme(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final title = text.titleLarge?.copyWith(
      fontSize: 21,
      fontWeight: FontWeight.w700,
    );
    final size = target(context);
    ButtonStyle style(ButtonStyle? base) =>
        (base ?? const ButtonStyle()).copyWith(
          minimumSize: WidgetStatePropertyAll(size),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        );
    return theme.copyWith(
      appBarTheme: theme.appBarTheme.copyWith(
        titleTextStyle: OperationSkin.isPictorial(theme)
            ? theme.appBarTheme.titleTextStyle?.copyWith(fontSize: 21)
            : title,
      ),
      textTheme: text.copyWith(
        titleLarge: title,
        bodySmall: text.bodySmall?.copyWith(fontSize: 13),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: style(theme.iconButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(
        style: style(theme.textButtonTheme.style),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: style(theme.filledButtonTheme.style),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: style(theme.outlinedButtonTheme.style),
      ),
    );
  }

  @override
  bool updateShouldNotify(LibraryLayout oldWidget) => false;
}

class LibraryToolbar extends StatelessWidget {
  const LibraryToolbar({
    super.key,
    this.leading,
    required this.title,
    required this.actions,
  });

  final Widget? leading;
  final Widget title;
  final List<Widget> actions;
  static const titleStyle = TextStyle(
    fontSize: 28,
    fontWeight: FontWeight.w800,
    height: 1.15,
  );

  @override
  Widget build(BuildContext context) {
    final inset = LibraryLayout.inset(context);
    final television = AppScope.of(context).television;
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, television ? 0 : 8, inset, 8),
      child: Container(
        foregroundDecoration: BoxDecoration(
          border: pictorial
              ? Border(bottom: BorderSide(color: theme.colorScheme.onSurface))
              : null,
        ),
        constraints: BoxConstraints(
          minHeight: LibraryLayout.toolbarHeight(context),
        ),
        child: Align(
          heightFactor: 1,
          child: OverflowBar(
            spacing: 12,
            overflowSpacing: 4,
            alignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  ?leading,
                  Flexible(
                    child: Semantics(
                      header: true,
                      child: DefaultTextStyle.merge(
                        style: pictorial
                            ? theme.textTheme.headlineMedium
                            : null,
                        child: title,
                      ),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: television ? 12 : 8,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: actions,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class LibraryActionBar extends StatelessWidget {
  const LibraryActionBar({super.key, required this.actions});

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final inset = LibraryLayout.inset(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(inset, 8, inset, 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            const gap = 8.0;
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final capacity = ((constraints.maxWidth + gap) / (84 * scale + gap))
                .floor()
                .clamp(1, actions.length);
            final rows = (actions.length / capacity).ceil();
            final columns = (actions.length / rows).ceil();
            final width =
                math.max(0.0, constraints.maxWidth - (columns - 1) * gap) /
                columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final action in actions)
                  ConstrainedBox(
                    constraints: BoxConstraints.tightFor(
                      width: width,
                    ).copyWith(minHeight: 48),
                    child: action,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
