import 'package:flutter/material.dart';

import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';

class SourceDialog extends StatelessWidget {
  const SourceDialog({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
    this.scrollable = false,
  });

  final Widget title;
  final Widget content;
  final List<Widget> actions;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    return AlertDialog(
      backgroundColor: isle ? theme.colorScheme.surfaceContainer : null,
      titleTextStyle: isle ? theme.textTheme.titleLarge : null,
      insetPadding: isle
          ? const EdgeInsets.symmetric(
              horizontal: IsleTheme.pageInset,
              vertical: 24,
            )
          : null,
      title: title,
      content: content,
      scrollable: scrollable,
      actions: actions,
    );
  }
}

class SourceActionRow extends StatelessWidget {
  const SourceActionRow({
    super.key,
    required this.details,
    required this.actions,
    required this.stackBelow,
  });

  final Widget details;
  final List<Widget> actions;
  final double stackBelow;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final stack =
          OperationSkin.isIsle(Theme.of(context)) &&
          constraints.maxWidth <
              stackBelow * MediaQuery.textScalerOf(context).scale(14) / 14;
      return Flex(
        direction: stack ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: stack
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.center,
        spacing: 8,
        children: [
          Flexible(
            flex: stack ? 0 : 1,
            fit: stack ? FlexFit.loose : FlexFit.tight,
            child: SizedBox(width: double.infinity, child: details),
          ),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: actions,
          ),
        ],
      );
    },
  );
}

class SourceBatchLayout extends StatelessWidget {
  const SourceBatchLayout({
    super.key,
    required this.list,
    required this.actions,
    this.stretch = true,
  });

  final Widget list;
  final Widget? actions;
  final bool stretch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final inset = isle ? IsleTheme.pageInset : 16.0;
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          Expanded(child: list),
          if (actions case final actions?)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: isle ? constraints.maxHeight * .6 : double.infinity,
              ),
              child: Material(
                color: isle ? theme.colorScheme.surfaceContainer : null,
                elevation: isle ? 0 : 2,
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    primary: false,
                    padding: EdgeInsets.fromLTRB(inset, 4, inset, 8),
                    child: SizedBox(
                      width: stretch || isle ? double.infinity : null,
                      child: actions,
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

class SourceGroupOption extends StatelessWidget {
  const SourceGroupOption({
    super.key,
    required this.label,
    required this.onPressed,
    this.selected,
    this.compact = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool? selected;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final color = isle && selected == true ? theme.colorScheme.primary : null;
    final text = Text(
      label,
      style: isle ? theme.textTheme.bodyLarge?.copyWith(color: color) : null,
    );
    return SimpleDialogOption(
      onPressed: onPressed,
      padding: isle
          ? const EdgeInsets.symmetric(horizontal: 24, vertical: 14)
          : null,
      child: Semantics(
        selected: isle ? selected : null,
        child: selected == null
            ? text
            : Row(
                spacing: compact ? 10 : 12,
                children: [
                  Icon(
                    selected!
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    size: compact && !isle ? 18 : 20,
                    color: color,
                  ),
                  Expanded(child: text),
                ],
              ),
      ),
    );
  }
}

ButtonStyle? sourceRemovalStyle(BuildContext context) {
  final theme = Theme.of(context);
  if (!OperationSkin.isIsle(theme)) return null;
  return FilledButton.styleFrom(
    backgroundColor: theme.colorScheme.error,
    foregroundColor: theme.colorScheme.onError,
  );
}
