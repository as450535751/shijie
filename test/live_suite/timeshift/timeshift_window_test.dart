import 'dart:convert';
import 'dart:math';

import 'package:duanju_app/ui/live/timeshift/timeshift_window.dart';
import 'package:flutter_test/flutter_test.dart';

Duration _s(int seconds) => Duration(seconds: seconds);

TimeshiftSample? _read(
  List<(num, num)> pairs,
  int position, {
  bool eof = false,
  int? total = 2000,
  int? forward = 200,
}) => TimeshiftSample.fromMpv(
  jsonEncode({
    'seekable-ranges': [
      for (final range in pairs) {'start': range.$1, 'end': range.$2},
    ],
    'eof': eof,
    'total-bytes': ?total,
    'fw-bytes': ?forward,
  }),
  _s(position),
);

void main() {
  test('duration, buffer endpoints and malformed data cannot create ranges', () {
    for (final text in [
      '',
      '{',
      'null',
      '[]',
      '{"duration":120,"seekable":true,"cache-end":100,"eof":false}',
      '{"seekable-ranges":[{"start":0,"end":20}]}',
      '{"seekable-ranges":[{"start":0,"end":1e999}],"eof":false}',
      '{"seekable-ranges":[{"start":"0","end":20}],"eof":false}',
      '{"seekable-ranges":[null],"eof":false}',
      '{"seekable-ranges":[{"start":0,"end":15}],"eof":false,"eof-cached":true}',
      ' ' * 65537,
    ]) {
      expect(TimeshiftSample.fromMpv(text, _s(1)), isNull);
    }
    expect(_read([], 10), isNull);
    expect(_read([(0, 60)], -1), isNull);
    expect(_read([(0, 60)], 30, eof: true), isNull);
    expect(_read([(0, 60), (2, 2)], 30), isNull);
    expect(_read([(-1, 30)], 10), isNull);
    expect(_read([(30, 10)], 20), isNull);
    expect(_read(List.filled(257, (0, 10)), 1), isNull);
  });

  test(
    'adjacent, nested and overlapping segments give exact rewind targets',
    () {
      final window = _read([
        (38.5, 46.75),
        (10, 20),
        (30, 39),
        (15, 17),
        (20, 30),
      ], 40)!.window()!;
      expect(window.range.start, _s(10));
      expect(window.behind, const Duration(milliseconds: 6750));
      expect(window.target(TimeshiftStep.ten), _s(30));
      expect(window.target(TimeshiftStep.thirty), _s(10));
    },
  );

  test('does not jump across a hole, older segment or missing position', () {
    final pieces = [(0, 30), (30.001, 55)];
    expect(_read(pieces, 22)!.window(), isNull);
    expect(_read(pieces, 56)!.window(), isNull);
    final window = _read(pieces, 50)!.window()!;
    expect(window.target(TimeshiftStep.ten), _s(40));
    expect(window.target(TimeshiftStep.thirty), isNull);
    expect(_read(pieces, 40)!.window()!.target(TimeshiftStep.ten), isNull);
    expect(_read(pieces, 55)!.window()!.behind, Duration.zero);
    expect(_read(pieces, 54)!.window(floor: _s(55)), isNull);
  });

  test(
    'rewind never leaves the newest continuous interval in random ranges',
    () {
      final random = Random(12129);
      for (var iteration = 0; iteration < 500; iteration++) {
        final spans = List.generate(1 + random.nextInt(8), (_) {
          final start = random.nextInt(120);
          return (start, start + 1 + random.nextInt(45));
        });
        final end = spans.map((s) => s.$2).reduce(max);
        final position = random.nextInt(end + 2);
        final sample = _read(spans, position)!;
        final window = sample.window();
        for (final step in TimeshiftStep.values) {
          final expected = position - step.amount.inSeconds;
          final covered =
              position <= end &&
              expected >= 0 &&
              Iterable<int>.generate(end - expected).every(
                (i) => spans.any(
                  (s) => s.$1 <= i + expected && s.$2 > i + expected,
                ),
              );
          expect(window?.target(step), covered ? _s(expected) : null);
        }
      }
    },
  );

  test(
    'time and byte caps hold at all three limits even when playback stops',
    () {
      for (final choice in TimeshiftBuffer.values.skip(1)) {
        final seconds = choice.minutes * 60;
        final sample = _read([(0, seconds + 20)], seconds + 10)!;
        final limit = TimeshiftLimit(choice, sample, Duration.zero);
        expect(limit.update(sample, Duration.zero), inInclusiveRange(1, 1800));
        expect(limit.floor, _s(20));
        expect(limit.update(sample, _s(7)), isNotNull);
        expect(limit.floor, _s(27));
        final next = _read([(12, seconds + 23)], seconds + 15)!;
        expect(limit.update(next, _s(8)), isNotNull);
        expect(limit.floor, _s(28));
        expect(limit.update(next, _s(seconds + 8)), isNull);
        expect(
          choice.backBytes + TimeshiftBuffer.maxForwardBytes,
          lessThanOrEqualTo(128 * 1024 * 1024),
        );
      }
    },
  );

  test('a sliding start cannot be undone by a broader later range', () {
    final initial = _read([(0, 60)], 52)!;
    final limit = TimeshiftLimit(TimeshiftBuffer.five, initial, Duration.zero);
    final later = _read([(33, 70)], 62)!;
    expect(limit.update(later, _s(10)), TimeshiftBuffer.five.backBytes);
    expect(limit.floor, _s(33));
    final wide = _read([(0, 74)], 61)!;
    expect(limit.update(wide, _s(14)), lessThan(1800));
    expect(
      wide.window(floor: limit.floor)!.target(TimeshiftStep.thirty),
      isNull,
    );
    expect(limit.update(_read([(0, 99)], 30)!, _s(15)), 0);
  });

  test(
    'missing memory data, a discontinuity or a clock reset invalidates the limit',
    () {
      final initial = _read([(0, 60)], 59)!;
      final limit = TimeshiftLimit(TimeshiftBuffer.five, initial, _s(1));
      for (final sample in [
        _read([(0, 61)], 58, total: null),
        _read([(0, 61)], 58, forward: null),
        _read([(0, 61)], 58, forward: 2100),
        _read([(0, 61)], 58, total: 81 * 1024 * 1024),
        _read([(0, 50)], 40),
        _read([(61, 90)], 70),
      ]) {
        expect(limit.update(sample!, _s(2)), isNull);
      }
      expect(limit.update(initial, Duration.zero), isNull);
    },
  );
}
