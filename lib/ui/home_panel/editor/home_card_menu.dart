import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../theme/operation_skin.dart';
import '../../theme/pictorial_theme.dart';

class HomeCardMenu extends StatelessWidget {
  const HomeCardMenu({
    super.key,
    required this.enabled,
    required this.onEdit,
    required this.onUp,
    required this.onDown,
    required this.onDelete,
    this.onHide,
  });

  final bool enabled;
  final VoidCallback onEdit;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback onDelete;
  final VoidCallback? onHide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pictorial = OperationSkin.isPictorial(theme);
    Widget option(IconData icon, String label, VoidCallback? action) =>
        MenuItemButton(
          overflowAxis: pictorial ? Axis.vertical : Axis.horizontal,
          style: const ButtonStyle(
            minimumSize: WidgetStatePropertyAll(Size.square(44)),
            visualDensity: VisualDensity.standard,
          ),
          leadingIcon: Icon(icon),
          onPressed: enabled ? action : null,
          child: Text(label),
        );
    return MenuAnchor(
      crossAxisUnconstrained: !pictorial,
      style: pictorial
          ? MenuStyle(
              backgroundColor: WidgetStatePropertyAll(colors.surfaceContainer),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    PictorialTheme.groupRadius,
                  ),
                ),
              ),
              side: WidgetStatePropertyAll(
                BorderSide(
                  color: MediaQuery.highContrastOf(context)
                      ? colors.outline
                      : colors.outlineVariant,
                ),
              ),
            )
          : null,
      menuChildren: [
        option(Icons.edit_outlined, tr('编辑卡片'), onEdit),
        if (onHide != null)
          option(Icons.visibility_off_outlined, tr('隐藏'), onHide),
        option(Icons.arrow_upward_rounded, tr('上移'), onUp),
        option(Icons.arrow_downward_rounded, tr('下移'), onDown),
        option(Icons.delete_outline_rounded, tr('删除'), onDelete),
      ],
      builder: (context, menu, _) => IconButton(
        tooltip: tr('更多'),
        onPressed: enabled ? (menu.isOpen ? menu.close : menu.open) : null,
        icon: const Icon(Icons.more_horiz_rounded),
      ),
    );
  }
}
