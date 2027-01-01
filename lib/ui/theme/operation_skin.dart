import 'package:flutter/material.dart';

import '../../interface_skin.dart';
import 'frosted_theme.dart';

export '../../interface_skin.dart';
export 'frosted_theme.dart';

class OperationSkin extends ThemeExtension<OperationSkin> {
  const OperationSkin({
    InterfaceSkin? skin,
    bool? frosted,
    this.seed,
    this.television = false,
    this.pureBlack = false,
  }) : skin =
           skin ??
           (frosted == null
               ? InterfaceSkin.defaultSkin
               : frosted
               ? InterfaceSkin.glass
               : InterfaceSkin.classic);

  final InterfaceSkin skin;
  final Color? seed;
  final bool television;
  final bool pureBlack;

  bool get frosted => skin == InterfaceSkin.glass;

  static OperationSkin of(ThemeData theme) =>
      theme.extension<OperationSkin>() ?? const OperationSkin();

  static InterfaceSkin skinOf(ThemeData theme) => of(theme).skin;

  static bool isIsle(ThemeData theme) => skinOf(theme) == InterfaceSkin.isle;

  static bool isPictorial(ThemeData theme) =>
      skinOf(theme) == InterfaceSkin.pictorial;

  static bool isFrosted(ThemeData theme) => of(theme).frosted;

  static bool usesStaticGlass(ThemeData theme) =>
      isFrosted(theme) && !FrostedTheme.useBackdropBlur;

  @override
  OperationSkin copyWith({
    InterfaceSkin? skin,
    bool? frosted,
    Color? seed,
    bool? television,
    bool? pureBlack,
  }) => OperationSkin(
    skin: skin ?? (frosted == null ? this.skin : null),
    frosted: frosted,
    seed: seed ?? this.seed,
    television: television ?? this.television,
    pureBlack: pureBlack ?? this.pureBlack,
  );

  @override
  OperationSkin lerp(OperationSkin? other, double t) =>
      t < 0.5 ? this : other ?? const OperationSkin();
}

class OperationSurface extends StatelessWidget {
  const OperationSurface({
    super.key,
    required this.child,
    required this.color,
    this.borderRadius,
    this.frostedRadius,
    this.side = BorderSide.none,
    this.clipBehavior = Clip.antiAlias,
    this.elevation = 0,
    this.grouped = false,
    this.overVideo = false,
  });

  final Widget child;
  final Color color;
  final BorderRadius? borderRadius;
  final BorderRadius? frostedRadius;
  final BorderSide side;
  final Clip clipBehavior;
  final double elevation;
  final bool grouped;
  final bool overVideo;

  @override
  Widget build(BuildContext context) {
    if (OperationSkin.isFrosted(Theme.of(context))) {
      return FrostedSurface(
        borderRadius: frostedRadius ?? borderRadius ?? BorderRadius.zero,
        grouped: grouped,
        overVideo: overVideo,
        child: child,
      );
    }
    return Material(
      color: color,
      elevation: elevation,
      clipBehavior: clipBehavior,
      borderRadius: side == BorderSide.none ? borderRadius : null,
      shape: side == BorderSide.none
          ? null
          : RoundedRectangleBorder(
              borderRadius: borderRadius ?? BorderRadius.zero,
              side: side,
            ),
      child: child,
    );
  }
}

class OperationBackdrop extends StatefulWidget {
  const OperationBackdrop({super.key, required this.child});

  final Widget child;

  @override
  State<OperationBackdrop> createState() => _OperationBackdropState();
}

class _OperationBackdropState extends State<OperationBackdrop> {
  final _content = GlobalKey();
  late final _group = BackdropKey();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final child = KeyedSubtree(key: _content, child: widget.child);
    final skin = OperationSkin.of(theme);
    if (!skin.frosted || MediaQuery.highContrastOf(context)) return child;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: FrostedBackground(
              theme.colorScheme,
              pureBlack: skin.pureBlack,
            ),
          ),
        ),
        if (FrostedTheme.useBackdropBlur)
          BackdropGroup(backdropKey: _group, child: child)
        else
          child,
      ],
    );
  }
}

Future<T?> showOperationSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool? showDragHandle,
}) {
  final glass = OperationSkin.isFrosted(Theme.of(context));
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    showDragHandle: glass ? false : showDragHandle,
    backgroundColor: glass ? Colors.transparent : null,
    elevation: glass ? 0 : null,
    builder: glass
        ? (context) => FrostedSheet(
            showHandle: showDragHandle == true,
            child: Builder(builder: builder),
          )
        : builder,
  );
}
