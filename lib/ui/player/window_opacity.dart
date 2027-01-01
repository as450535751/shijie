import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_device.dart';
import '../../app_language.dart';
import '../theme/operation_skin.dart';
import '../widgets/contained_slider.dart';

final _opacity = WindowOpacityController(
  (percent) =>
      AppDevice.channel.invokeMethod<bool>('setWindowOpacity', percent),
);

class WindowOpacityController extends ValueNotifier<int> {
  WindowOpacityController(
    this._apply, {
    this.timeout = const Duration(milliseconds: 400),
  }) : super(100);

  final Future<bool?> Function(int) _apply;
  final Duration timeout;
  Future<void> _writes = Future<void>.value();
  int _generation = 0;
  int _desired = 100;
  int _confirmed = 100;
  bool _uncertain = false;

  Future<void> setPercent(int percent, {bool force = false}) {
    final next = percent.clamp(10, 100);
    if (!force && value == next && !_uncertain) return _writes;
    final generation = ++_generation;
    _desired = next;
    value = next;
    return _writes = _writes.then((_) async {
      for (var attempt = 0; attempt < 2; attempt++) {
        if (generation != _generation) return;
        try {
          final pending = _apply(next);
          final applied = await pending.timeout(
            timeout,
            onTimeout: () {
              unawaited(
                pending.then<void>((success) {
                  if (success != true) return;
                  if (_desired != next) {
                    unawaited(setPercent(_desired, force: true));
                  } else {
                    _confirmed = next;
                    _uncertain = false;
                    value = next;
                  }
                }, onError: (Object _) {}),
              );
              return false;
            },
          );
          if (applied == true) {
            _confirmed = next;
            _uncertain = false;
            return;
          }
        } catch (_) {
          _uncertain = true;
        }
      }
      _uncertain = true;
      if (generation == _generation) value = _confirmed;
    });
  }
}

void resetWindowOpacity() => unawaited(_opacity.setPercent(100, force: true));

class WindowOpacitySlider extends StatelessWidget {
  const WindowOpacitySlider({
    super.key,
    this.onDragging,
    this.height = 156,
    this.horizontal = false,
  });

  final ValueChanged<bool>? onDragging;
  final double height;
  final bool horizontal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final adaptive =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    final active = adaptive ? theme.colorScheme.primary : Colors.white;
    final foreground = adaptive ? theme.colorScheme.onSurface : Colors.white;
    return SizedBox(
      width: horizontal ? null : 44,
      height: height,
      child: ValueListenableBuilder<int>(
        valueListenable: _opacity,
        builder: (context, percent, _) => Flex(
          direction: horizontal ? Axis.horizontal : Axis.vertical,
          children: [
            Tooltip(
              message: tr('恢复默认'),
              child: TextButton(
                onPressed: resetWindowOpacity,
                style: TextButton.styleFrom(
                  foregroundColor: foreground,
                  fixedSize: const Size(44, 24),
                  minimumSize: Size.zero,
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('$percent%'),
                ),
              ),
            ),
            Expanded(
              child: RotatedBox(
                quarterTurns: horizontal ? 0 : -1,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    activeTrackColor: active,
                    thumbColor: active,
                    inactiveTrackColor: foreground.withValues(alpha: .25),
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 7,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 12,
                    ),
                  ),
                  child: ContainedSlider(
                    slider: Slider(
                      value: percent.toDouble(),
                      min: 10,
                      max: 100,
                      divisions: 90,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      semanticFormatterCallback: (value) =>
                          tr('窗口不透明度 {0}%', [value.round()]),
                      onChangeStart: (_) => onDragging?.call(true),
                      onChanged: (value) =>
                          unawaited(_opacity.setPercent(value.round())),
                      onChangeEnd: (_) => onDragging?.call(false),
                    ),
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
