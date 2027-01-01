import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../app_scope.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';

ScrollBehavior? explorationScrollBehavior(BuildContext context) {
  if (!desktopPlatform) return null;
  final behavior = ScrollConfiguration.of(context);
  return behavior.copyWith(
    scrollbars: false,
    dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
  );
}

final _playerPageSpring = SpringDescription.withDampingRatio(
  mass: .5,
  stiffness: 400,
  ratio: 1,
);

class PlayerPagePhysics extends BouncingScrollPhysics {
  const PlayerPagePhysics({super.parent, this.firstPage = 0});

  final int firstPage;

  @override
  PlayerPagePhysics applyTo(ScrollPhysics? ancestor) =>
      PlayerPagePhysics(parent: buildParent(ancestor), firstPage: firstPage);

  @override
  SpringDescription get spring => _playerPageSpring;

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    final minimum = position.viewportDimension * firstPage;
    if (firstPage > 0 && value < minimum && value < position.pixels) {
      return value - (position.pixels < minimum ? position.pixels : minimum);
    }
    return super.applyBoundaryConditions(position, value);
  }
}

class ExplorationPlayerControls {
  const ExplorationPlayerControls({
    required this.onBack,
    required this.onHome,
    required this.onOrientation,
    required this.onStep,
    this.onGroup,
    this.onFollow,
    this.following = false,
    this.hideVideo = false,
    this.loadingCover,
    this.canGoBack = false,
    this.groupName = '',
  });

  final VoidCallback onBack;
  final VoidCallback onHome;
  final VoidCallback onOrientation;

  final ValueChanged<int> onStep;
  final VoidCallback? onGroup;
  final VoidCallback? onFollow;
  final bool following;
  final bool hideVideo;
  final Widget? loadingCover;
  final bool canGoBack;
  final String groupName;
}

class ExplorationGroupButton extends StatelessWidget {
  const ExplorationGroupButton({super.key, required this.controls});

  final ExplorationPlayerControls controls;

  @override
  Widget build(BuildContext context) {
    final name = controls.groupName;
    final onGroup = controls.onGroup;
    final isle = OperationSkin.isIsle(Theme.of(context));
    if (onGroup == null) {
      return Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white70, fontSize: 12),
      );
    }
    return TextButton(
      onPressed: onGroup,
      style: TextButton.styleFrom(
        foregroundColor: isle
            ? Theme.of(context).colorScheme.onSurface
            : Colors.white,
        backgroundColor: isle
            ? Theme.of(context).colorScheme.surfaceContainerHigh
            : null,
        minimumSize: isle ? IsleTheme.touchTarget : const Size(0, 22),
        padding: isle
            ? const EdgeInsets.symmetric(horizontal: 8)
            : EdgeInsets.zero,
        alignment: AlignmentDirectional.centerStart,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 12),
        shape: isle
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
              )
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          Flexible(
            child: Text(
              name.isEmpty ? tr('选择站源分组') : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const Icon(Icons.expand_more_rounded, size: 16),
        ],
      ),
    );
  }
}
