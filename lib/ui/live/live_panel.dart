import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../player/playback_sheets.dart' show playerTheme;
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';

class LivePanelAnchor {
  LivePanelAnchor({required this.onLayout, this.channelHeight});

  final GlobalKey key = GlobalKey();
  final VoidCallback onLayout;
  final ValueListenable<double?>? channelHeight;
  bool _side = false;
  bool _dismissPending = false;
  bool get side => _side;

  void dismiss() {
    if (_dismissPending) return;
    _dismissPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _dismissPending = false;
      final context = key.currentContext;
      if (context != null && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

bool livePanelAtSide(Size size, EdgeInsets safe) {
  final width = size.width - safe.horizontal;
  return width >= 500 && width > size.height - safe.vertical;
}

double livePanelSideWidth(double availableWidth) =>
    math.min(availableWidth - 12, (availableWidth * .36).clamp(300.0, 340.0));

Future<T?> showLivePanel<T>(
  BuildContext context, {
  required String title,
  required WidgetBuilder builder,
  LivePanelAnchor? compact,
}) {
  if (compact != null) {
    return showGeneralDialog<T>(
      context: context,
      useRootNavigator: false,
      requestFocus: true,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: const Color(0x26000000),
      transitionDuration: Motion.of(context, Motion.short),
      pageBuilder: (context, animation, _) => _CompactLivePanel(
        anchor: compact,
        progress: animation.drive(CurveTween(curve: Motion.enter)),
        title: title,
        builder: builder,
      ),
    );
  }
  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: false,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: const Color(0x47000000),
    transitionDuration: Motion.of(context, Motion.medium),
    pageBuilder: (context, animation, _) => SafeArea(
      child: LayoutBuilder(
        builder: (context, bounds) {
          final theme = playerTheme(context);
          final pictorial = OperationSkin.isPictorial(theme);
          final side =
              bounds.maxWidth >= 500 && bounds.maxWidth > bounds.maxHeight;
          final width = side
              ? (bounds.maxWidth * .44).clamp(300.0, 408.0)
              : 520.0;
          final height = side
              ? bounds.maxHeight.clamp(0.0, 640.0)
              : (bounds.maxHeight * .62).clamp(320.0, 600.0);
          final progress = animation.drive(CurveTween(curve: Motion.enter));
          return Align(
            alignment: side ? Alignment.centerRight : Alignment.bottomCenter,
            child: SlideTransition(
              position: Tween(
                begin: side ? const Offset(.12, 0) : const Offset(0, .12),
                end: Offset.zero,
              ).animate(progress),
              child: FadeTransition(
                opacity: progress,
                child: Padding(
                  padding: EdgeInsets.all(side ? 10 : 8),
                  child: Theme(
                    data: theme,
                    child: OperationSurface(
                      color: theme.colorScheme.surfaceContainerLow,
                      overVideo: true,
                      borderRadius: BorderRadius.circular(
                        pictorial
                            ? PictorialTheme.groupRadius
                            : side
                            ? 18
                            : 22,
                      ),
                      side: pictorial
                          ? BorderSide(color: theme.colorScheme.outlineVariant)
                          : BorderSide.none,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: width,
                          maxHeight: height,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _PanelHeader(title: title, side: side),
                            Flexible(child: Builder(builder: builder)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _CompactLivePanel extends StatelessWidget {
  const _CompactLivePanel({
    required this.anchor,
    required this.progress,
    required this.title,
    required this.builder,
  });

  final LivePanelAnchor anchor;
  final Animation<double> progress;
  final String title;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    final theme = playerTheme(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final media = MediaQuery.of(context);
    final safe = media.viewPadding;
    return LayoutBuilder(
      builder: (context, bounds) {
        final size = bounds.biggest;
        final side = livePanelAtSide(size, safe);
        final availableWidth = math.max(0.0, size.width - safe.horizontal);
        final width = side
            ? livePanelSideWidth(availableWidth)
            : math.min(availableWidth, 520.0);
        final keyboard = media.viewInsets.bottom;
        final bottom = side ? 0.0 : math.max(0.0, safe.bottom - keyboard);
        final margin = EdgeInsets.fromLTRB(
          safe.left,
          safe.top + (side ? 22 : 0),
          safe.right + (side ? 12 : 0),
          side ? math.max(keyboard, safe.bottom) + 22 : keyboard,
        );
        final maxHeight = math.min(
          math.max(0.0, size.height - margin.vertical),
          side ? 604.0 : math.min(size.height * .72, 604 + bottom),
        );
        final panel = NotificationListener<SizeChangedLayoutNotification>(
          onNotification: (_) {
            anchor.onLayout();
            return false;
          },
          child: SizeChangedLayoutNotifier(
            key: anchor.key,
            child: SlideTransition(
              position: Tween(
                begin: side ? const Offset(.12, 0) : const Offset(0, .12),
                end: Offset.zero,
              ).animate(progress),
              child: Theme(
                data: theme,
                child: OperationSurface(
                  color: theme.colorScheme.surfaceContainerLow,
                  overVideo: true,
                  borderRadius: side
                      ? BorderRadius.circular(
                          pictorial ? PictorialTheme.groupRadius : 16,
                        )
                      : BorderRadius.vertical(
                          top: Radius.circular(
                            pictorial ? PictorialTheme.groupRadius : 22,
                          ),
                        ),
                  side: pictorial
                      ? BorderSide(color: theme.colorScheme.outlineVariant)
                      : BorderSide.none,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: bottom),
                    child: MediaQuery(
                      data: media.copyWith(size: size),
                      child: anchor.channelHeight == null
                          ? Builder(builder: builder)
                          : Semantics(
                              namesRoute: true,
                              label: title,
                              child: Builder(builder: builder),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        Widget constrain(double? limit, Widget child) => ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: width,
            maxWidth: width,
            maxHeight: limit == null || side
                ? maxHeight
                : math.min(maxHeight, limit),
          ),
          child: child,
        );
        anchor._side = side;
        anchor.onLayout();
        return Padding(
          padding: margin,
          child: Align(
            alignment: side ? Alignment.centerRight : Alignment.bottomCenter,
            child: switch (anchor.channelHeight) {
              final limit? => ValueListenableBuilder<double?>(
                valueListenable: limit,
                builder: (_, value, child) => constrain(value, child!),
                child: panel,
              ),
              null => constrain(null, panel),
            },
          ),
        );
      },
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.title, required this.side});

  final String title;
  final bool side;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    void dismiss(DragEndDetails details) {
      if ((details.primaryVelocity ?? 0) > 250) Navigator.maybePop(context);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragEnd: side ? null : dismiss,
      onHorizontalDragEnd: side ? dismiss : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!side)
            Container(
              width: 32,
              height: 4,
              margin: const EdgeInsets.only(top: 9),
              decoration: BoxDecoration(
                color: pictorial ? theme.colorScheme.outline : Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(18, side ? 6 : 0, 6, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: pictorial
                        ? theme.appBarTheme.titleTextStyle
                        : theme.textTheme.titleMedium?.copyWith(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                  ),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, size: 21),
                ),
              ],
            ),
          ),
          if (pictorial) const Divider(),
        ],
      ),
    );
  }
}
