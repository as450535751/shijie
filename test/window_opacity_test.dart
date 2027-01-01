import 'dart:async';

import 'package:duanju_app/ui/player/mini_player.dart';
import 'package:duanju_app/ui/player/player_input.dart';
import 'package:duanju_app/ui/player/window_opacity.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('coalesces pending writes and clamps both ends', () async {
    final writes = <int>[];
    final control = WindowOpacityController((value) async {
      writes.add(value);
      return true;
    });
    await control.setPercent(-1);
    await Future.wait([
      control.setPercent(64),
      control.setPercent(58),
      control.setPercent(101),
    ]);
    await control.setPercent(100);
    await control.setPercent(100, force: true);
    expect(writes, [10, 100, 100]);
  });

  for (final failure in ['missing', 'error', 'unconfirmed']) {
    test('retries reset after $failure', () async {
      var attempts = 0;
      var actual = 100;
      final control = WindowOpacityController((value) async {
        if (value == 100 && ++attempts == 1) {
          if (failure == 'missing') throw MissingPluginException();
          if (failure == 'error') throw PlatformException(code: 'write');
          return false;
        }
        actual = value;
        return true;
      });
      await control.setPercent(42);
      await control.setPercent(100, force: true);
      expect(attempts, 2);
      expect(actual, 100);
      expect(control.value, actual);
    });
  }

  test('failed writes keep the last confirmed level and allow retry', () async {
    var available = true;
    final control = WindowOpacityController((_) async => available);
    await control.setPercent(42);
    available = false;
    await control.setPercent(100, force: true);
    expect(control.value, 42);
    available = true;
    await control.setPercent(100);
    expect(control.value, 100);
  });

  test('reset survives a stalled write and a late completion', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final restored = Completer<void>();
    var resets = 0;
    var actual = 100;
    final control = WindowOpacityController((value) async {
      if (value == 42) {
        started.complete();
        await release.future;
      }
      actual = value;
      if (value == 100 && ++resets == 2) restored.complete();
      return true;
    }, timeout: const Duration(milliseconds: 20));
    unawaited(control.setPercent(42));
    await started.future;
    await control.setPercent(100, force: true);
    expect(resets, 1);
    release.complete();
    await restored.future.timeout(const Duration(seconds: 2));
    expect(actual, 100);
    expect(control.value, actual);
  });

  test('late reset after two timeouts never reapplies the old level', () async {
    final release = Completer<void>();
    final writes = <int>[];
    final control = WindowOpacityController((value) async {
      if (value == 100) await release.future;
      writes.add(value);
      return true;
    }, timeout: const Duration(milliseconds: 10));
    await control.setPercent(42);
    await control.setPercent(100, force: true);
    expect(control.value, 42);
    release.complete();
    await Future<void>.delayed(Duration.zero);
    expect(control.value, 100);
    expect(writes, [42, 100, 100]);
  });

  test('different transforms preserve the same pointer claim', () {
    const event = PointerDownEvent(pointer: 2, buttons: kBackMouseButton);
    PlayerPointerClaim.claim(
      event.transformed(Matrix4.diagonal3Values(2, 2, 1)),
    );
    expect(
      PlayerPointerClaim.isClaimed(event.transformed(Matrix4.identity())),
      isTrue,
    );
    expect(
      PlayerPointerClaim.isClaimed(const PointerDownEvent(pointer: 3)),
      isFalse,
    );
  });

  test('mini control bounds stay disjoint around aspect and scale limits', () {
    final sizes = <Size>{
      const Size(200, 84),
      const Size(232, 97),
      const Size(320, 140),
      const Size(216, 96),
      const Size(208, 117),
      for (final scale in [1.0, 1.25, 1.5, 2.0])
        for (var w = 200; w <= 480; w++)
          Size(w.toDouble(), (w * scale * 9 / 16).round() / scale),
    };
    for (final size in {...sizes, for (final s in sizes) s.flipped}) {
      for (final adaptive in [true, false]) {
        for (final open in [true, false]) {
          final layout = MiniControlLayout(
            size,
            adaptive: adaptive,
            open: open,
          );
          final width = size.width - 12;
          final height = size.height - 12;
          final window = layout.windowButton;
          final group = layout.button * 3;
          final used = layout.singleRow ? window * 3 + group : window * 3;
          expect(used, lessThanOrEqualTo(width + 1e-6));
          expect(window, greaterThanOrEqualTo(23));
          final bottom = height - (layout.showProgress ? layout.track : 0);
          final free =
              bottom -
              (layout.showTransport && !layout.singleRow
                  ? layout.vertical
                        ? group
                        : layout.button
                  : 0);
          expect(window, lessThanOrEqualTo(free + 1e-6));
          if (!open) continue;
          final rect = layout.panel;
          expect(rect.top, greaterThanOrEqualTo(6 + window));
          expect(rect.bottom, lessThanOrEqualTo(free + 6 + 1e-6));
          expect(rect.left, greaterThanOrEqualTo(6 - 1e-6));
          expect(rect.right, lessThanOrEqualTo(size.width - 6 + 1e-6));
          final travel = layout.horizontal ? rect.width - 68 : rect.height - 48;
          expect(travel, greaterThanOrEqualTo(48));
        }
      }
    }
  });
}
