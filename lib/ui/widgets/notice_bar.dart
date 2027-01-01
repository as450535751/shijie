import 'package:flutter/material.dart';

import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';

enum NoticeKind { info, success, error }

SnackBar noticeBar(
  String message, {
  NoticeKind kind = NoticeKind.info,
  Duration duration = const Duration(seconds: 4),
}) => SnackBar(
  behavior: SnackBarBehavior.floating,
  duration: duration,
  backgroundColor: Colors.transparent,
  elevation: 0,
  margin: const EdgeInsets.symmetric(horizontal: 24),
  padding: const EdgeInsets.symmetric(vertical: 12),
  shape: const RoundedRectangleBorder(),
  content: _Notice(message, kind),
);

class _Notice extends StatelessWidget {
  const _Notice(this.message, this.kind);
  final String message;
  final NoticeKind kind;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    final outlined = OperationSkin.isIsle(theme) || pictorial;
    final (icon, color) = switch (kind) {
      NoticeKind.info => (Icons.info_outline_rounded, colors.primary),
      NoticeKind.success => (
        Icons.check_circle_rounded,
        theme.brightness == Brightness.dark
            ? const Color(0xFF63DBAE)
            : const Color(0xFF13845F),
      ),
      NoticeKind.error => (Icons.error_outline_rounded, colors.error),
    };
    return Center(
      heightFactor: 1,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 480),
        padding: const EdgeInsets.fromLTRB(14, 12, 18, 12),
        decoration: ShapeDecoration(
          shape: outlined
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    pictorial
                        ? PictorialTheme.groupRadius
                        : IsleTheme.groupRadius,
                  ),
                  side: BorderSide(color: colors.outlineVariant),
                )
              : theme.snackBarTheme.shape ?? const StadiumBorder(),
          color: colors.surfaceContainer,
          shadows: outlined
              ? null
              : [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: theme.brightness == Brightness.dark ? .20 : .09,
                    ),
                    blurRadius: 9,
                    offset: const Offset(0, 2),
                  ),
                ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(icon, size: 20, color: color),
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .25,
                ),
                child: SingleChildScrollView(
                  child: Text(
                    message,
                    style: outlined ? theme.textTheme.bodyMedium : null,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
