import 'dart:math' as math;

import 'package:duanju_app/home_panel_preferences.dart';
import 'package:duanju_app/ui/home_panel/paging/home_panel_page_physics.dart';
import 'package:duanju_app/ui/home_panel/paging/home_panel_paging.dart';
import 'package:flutter/widgets.dart'
    show AxisDirection, PageMetrics, PageScrollPhysics;
import 'package:flutter_test/flutter_test.dart';

const _horizontal = HomePanelDirection.horizontal;
const _vertical = HomePanelDirection.vertical;

HomePanelPaging _plan({
  HomePanelDirection direction = _horizontal,
  int items = 9,
  double width = 390,
  double height = 320,
  double line = 20,
  int capacity = 3,
  HomePanelGroupMeasure? measure,
}) => HomePanelPaging(
  direction: direction,
  itemCount: items,
  width: width,
  maxHeight: height,
  titleLineHeight: line,
  measure: measure ?? (_, limit) => (capacity: capacity, height: limit),
);

void main() {
  test('卡片预算按可用高度计算并限高', () {
    double budget(HomePanelDirection direction, double height) =>
        homePanelCardBudget(direction: direction, availableHeight: height);
    expect(budget(_horizontal, 720), closeTo(417.6, 1e-9));
    expect(budget(_horizontal, 1280), 420);
    expect(budget(_vertical, 600), 510);
    expect(budget(_vertical, 720), 600);
    for (final direction in HomePanelDirection.values) {
      for (final height in [0.0, -1.0, double.nan]) {
        expect(budget(direction, height), 0);
      }
    }
  });

  test('无数据和不可用空间不测量也不占位', () {
    Never unused(double width, double height) => fail('不应请求布局');
    for (final plan in [
      _plan(items: 0, measure: unused),
      _plan(items: -1, measure: unused),
      for (final size in [-1.0, 0.0, 43.99, double.nan, double.infinity]) ...[
        _plan(width: size, measure: unused),
        _plan(height: size, measure: unused),
      ],
    ]) {
      expect(plan.groupCount, 0);
      expect(plan.height, 0);
      expect(plan.clampPage(2), 0);
      expect(plan.paged, isFalse);
      expect(() => plan.range(0), throwsRangeError);
    }
  });

  test('一项与刚好一组均不预留按钮或组间距', () {
    for (final direction in HomePanelDirection.values) {
      for (final items in [1, 3]) {
        var calls = 0;
        final plan = _plan(
          direction: direction,
          items: items,
          measure: (width, limit) {
            calls++;
            expect(width, 390);
            expect(limit, 320);
            return (capacity: 3, height: 125);
          },
        );
        expect(calls, 1);
        expect(plan.paged, isFalse);
        expect(plan.groupCount, 1);
        expect(plan.range(0), (start: 0, end: items));
        expect(plan.height, 125);
      }
    }
  });

  test('横向扣除控制区再测量，尾组只含剩余项', () {
    final plan = _plan(
      items: 7,
      measure: (_, height) => (capacity: height >= 300 ? 4 : 3, height: height),
    );
    expect(plan.paged, isTrue);
    expect(plan.groupHeight, 276);
    expect(plan.height, 320);
    expect(plan.groupCount, 3);
    expect(plan.range(0), (start: 0, end: 3));
    expect(plan.range(1), (start: 3, end: 6));
    expect(plan.range(2), (start: 6, end: 7));
    expect(() => plan.range(-1), throwsRangeError);
    expect(() => plan.range(3), throwsRangeError);
  });

  test('纵向预算含间距，组内容不足时不撑满整卡', () {
    const header = 84.0;
    final budget = homePanelCardBudget(
      direction: _vertical,
      availableHeight: 720,
    );
    final limits = <double>[];
    final plan = _plan(
      direction: _vertical,
      items: 3,
      height: budget - header,
      measure: (_, limit) {
        limits.add(limit);
        return (capacity: 2, height: 125);
      },
    );
    expect(limits, [516, 252]);
    expect(plan.paged, isFalse);
    expect(plan.groupCount, 2);
    expect(plan.range(0), (start: 0, end: 2));
    expect(plan.range(1), (start: 2, end: 3));
    expect(header + plan.height, 346);
  });

  test('过量输入与过大容量仍遵守组数和单组上限', () {
    for (final direction in HomePanelDirection.values) {
      final plan = _plan(direction: direction, items: 1000000, capacity: 999);
      expect(plan.capacity, 6);
      expect(plan.groupCount, direction == _horizontal ? 3 : 2);
      expect(plan.itemCount, direction == _horizontal ? 18 : 12);
      expect(plan.range(plan.groupCount - 1).end, plan.itemCount);
    }
  });

  test('按钮和组间距只用预算内的空间，窄窗优先单组', () {
    expect(_plan(height: 87.99).groupCount, 1);
    expect(_plan(height: 88).groupHeight, 44);
    expect(_plan(height: 88).paged, isTrue);
    expect(_plan(direction: _vertical, height: 99.99).groupCount, 1);
    expect(_plan(direction: _vertical, height: 100).groupCount, 2);
    expect(_plan(width: HomePanelPaging.controlsWidth - 1).paged, isFalse);
    expect(_plan(width: HomePanelPaging.controlsWidth).paged, isTrue);
  });

  test('字号和行高变化会提升摘要高度并收回放不下的组', () {
    expect(HomePanelPaging.minimumGroupHeight(20), 44);
    expect(HomePanelPaging.minimumGroupHeight(51.5), 68);
    expect(_plan(line: 51.5, height: 111).paged, isFalse);
    expect(_plan(line: 51.5, height: 112).groupHeight, 68);
    expect(_plan(direction: _vertical, line: 51.5, height: 147).groupCount, 1);
    expect(_plan(direction: _vertical, line: 51.5, height: 148).groupCount, 2);
  });

  test('压缩后反而减少作品或测量失败时保留完整单组', () {
    for (final direction in HomePanelDirection.values) {
      for (final reduced in [
        (capacity: 1, height: 120.0),
        (capacity: 6, height: 320.0),
        (capacity: 6, height: double.nan),
        (capacity: 0, height: 120.0),
      ]) {
        final plan = _plan(
          direction: direction,
          measure: (_, limit) =>
              limit == 320 ? (capacity: 5, height: 300) : reduced,
        );
        expect(plan.groupCount, 1);
        expect(plan.itemCount, 5);
        expect(plan.height, 300);
      }
    }
  });

  test('宽度、数据和方向改变后校正页码，不循环翻页', () {
    HomePanelPaging resized(double width) => _plan(
      width: width,
      measure: (w, h) => (capacity: w >= 700 ? 5 : 3, height: h),
    );
    expect(resized(390).clampPage(-1), 0);
    expect(resized(390).clampPage(3), 2);
    expect(resized(768).clampPage(2), 1);
    expect(_plan(items: 4).clampPage(2), 1);
    expect(_plan(items: 2).clampPage(1), 0);
    expect(_plan(direction: _vertical).clampPage(1), 0);
  });

  final metrics = PageMetrics(
    minScrollExtent: 0,
    maxScrollExtent: 800,
    pixels: 0,
    viewportDimension: 400,
    viewportFraction: 1,
    axisDirection: AxisDirection.right,
    devicePixelRatio: 2,
  );
  const instant = HomePanelInstantPagePhysics();

  test('减弱动效时拖动与甩动立即落在原生翻页终点', () {
    const normal = PageScrollPhysics();
    for (final offset in [40.0, 199.0, 201.0, 410.0, 710.0]) {
      for (final velocity in [-1200.0, 0.0, 1200.0]) {
        final position = metrics.copyWith(pixels: offset);
        final standard = normal.createBallisticSimulation(position, velocity)!;
        final snap = instant.createBallisticSimulation(position, velocity)!;
        expect(snap.isDone(0), isTrue);
        expect(snap.dx(0), 0);
        expect(snap.x(0), standard.x(10));
        expect(snap.x(0), isIn([0, 400, 800]));
      }
    }
  });

  test('首尾越界、已对齐、零宽或纵轴都不启动吸附', () {
    expect(instant.createBallisticSimulation(metrics, -1200), isNull);
    expect(
      instant.createBallisticSimulation(metrics.copyWith(pixels: 800), 1200),
      isNull,
    );
    for (final position in [
      metrics.copyWith(pixels: 400),
      metrics.copyWith(viewportDimension: 0),
      metrics.copyWith(pixels: 280, axisDirection: AxisDirection.down),
    ]) {
      expect(instant.createBallisticSimulation(position, 0), isNull);
    }
  });

  test('跨尺寸与数量的组合始终连续、有界且无重复项', () {
    for (final direction in HomePanelDirection.values) {
      for (final width in [140.0, 320.0, 390.0, 768.0, 1280.0]) {
        for (final height in [44.0, 88.0, 100.0, 186.5, 336.0, 516.0]) {
          for (final line in [20.0, 45.5, 72.0]) {
            for (var items = 0; items <= 21; items++) {
              final plan = _plan(
                direction: direction,
                items: items,
                width: width,
                height: height,
                line: line,
                measure: (w, h) => (
                  capacity: math.max(1, w ~/ (80 + line)) * (h >= 220 ? 2 : 1),
                  height: math.min(h, 240),
                ),
              );
              expect(plan.groupCount <= direction.maxGroups, isTrue);
              expect(plan.height >= 0 && plan.height <= height, isTrue);
              expect(plan.height.isFinite, isTrue);
              expect(
                plan.paged,
                direction == _horizontal && plan.groupCount > 1,
              );
              var end = 0;
              for (var i = 0; i < plan.groupCount; i++) {
                final range = plan.range(i);
                expect(range.start, end);
                expect(range.end - range.start, inInclusiveRange(1, 6));
                end = range.end;
              }
              expect(end, plan.itemCount);
              expect(end <= items && end <= direction.previewLimit, isTrue);
            }
          }
        }
      }
    }
  });
}
