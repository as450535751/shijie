import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../theme/tokens.dart' show Radii;
import 'focus_ring.dart';
import 'library_layout.dart';
import 'motion/motion_widgets.dart';

class StatusView extends StatelessWidget {
  const StatusView({
    super.key,
    required this.title,
    this.message,
    this.icon = Icons.movie_filter_outlined,
    this.action,
    this.onAction,
    this.secondaryAction,
    this.onSecondaryAction,
    this.autofocus = false,
  }) : loading = false;

  StatusView.loading({super.key, String? title})
    : title = title ?? tr('正在加载'),
      message = null,
      icon = null,
      action = null,
      onAction = null,
      secondaryAction = null,
      onSecondaryAction = null,
      autofocus = false,
      loading = true;

  final String title;
  final String? message;
  final String? secondaryAction;
  final VoidCallback? onSecondaryAction;
  final IconData? icon;
  final String? action;
  final VoidCallback? onAction;
  final bool autofocus;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final pictorial = OperationSkin.isPictorial(theme);
    final buttonRadius = pictorial
        ? PictorialTheme.controlRadius
        : isle
        ? Radii.sm
        : Radii.pill;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FadeSwitcher(
              scale: true,
              child: loading
                  ? const CircularProgressIndicator(key: ValueKey(true))
                  : Icon(
                      icon,
                      key: const ValueKey(false),
                      size: 56,
                      color: theme.colorScheme.primary,
                    ),
            ),
            const SizedBox(height: 20),
            Text(
              title,
              textAlign: TextAlign.center,
              style: pictorial
                  ? theme.appBarTheme.titleTextStyle
                  : isle || LibraryLayout.active(context)
                  ? theme.textTheme.titleLarge
                  : theme.textTheme.titleMedium,
            ),
            if (message case final message?) ...[
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (action != null || secondaryAction != null) ...[
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (action != null)
                    FocusRing(
                      radius: buttonRadius,
                      child: FilledButton.tonal(
                        style: isle
                            ? IsleTheme.tonalButton(theme.colorScheme)
                            : null,
                        autofocus: autofocus,
                        onPressed: onAction,
                        child: Text(action!),
                      ),
                    ),
                  if (secondaryAction != null)
                    FocusRing(
                      radius: buttonRadius,
                      child: OutlinedButton(
                        onPressed: onSecondaryAction,
                        child: Text(secondaryAction!),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
