import 'package:duanju_app/ui/live/adaptive/live_adaptive.dart';
import 'package:flutter_test/flutter_test.dart';

LiveAdaptiveCandidate<String> _line(
  String key, {
  String qualityId = '720p',
  int? qualityRank = 2,
  bool video = true,
}) => LiveAdaptiveCandidate(
  key: key,
  value: key,
  qualityId: qualityId,
  qualityRank: qualityRank,
  hasVideo: video,
);

void main() {
  final start = DateTime.utc(2026, 12, 29);

  test('ranking uses observed open, first frame, buffering and failures', () {
    final selector = LiveAdaptiveSelector<String>(clock: () => start);
    selector.record(
      const LiveAdaptiveAttempt(
        candidateKey: 'slow',
        opened: true,
        openDuration: Duration(seconds: 2),
        firstFrameDuration: Duration(seconds: 3),
        bufferingDuration: Duration(seconds: 4),
        observedDuration: Duration(seconds: 10),
      ),
      at: start,
    );
    selector.record(
      const LiveAdaptiveAttempt(
        candidateKey: 'fast',
        opened: true,
        openDuration: Duration(milliseconds: 600),
        firstFrameDuration: Duration(milliseconds: 800),
        bufferingDuration: Duration(milliseconds: 200),
        observedDuration: Duration(seconds: 10),
      ),
      at: start,
    );
    selector.record(
      const LiveAdaptiveAttempt(candidateKey: 'failed', opened: false),
      at: start,
    );
    final ranked = selector.rank([
      _line('slow'),
      _line('fast'),
      _line('unknown'),
      _line('failed'),
    ], at: start);
    expect(ranked.map((item) => item.candidate.key).take(2), ['fast', 'slow']);
    expect(ranked[2].candidate.key, 'unknown');
    expect(ranked[2].measured, isFalse);
    expect(ranked.last.coolingDown, isTrue);
  });

  test('same quality, video and pinned line are explicit preferences', () {
    final selector = LiveAdaptiveSelector<String>(clock: () => start);
    selector.record(
      const LiveAdaptiveAttempt(
        candidateKey: 'other-quality',
        opened: true,
        openDuration: Duration(milliseconds: 1),
        firstFrameDuration: Duration(milliseconds: 1),
      ),
      at: start,
    );
    selector.record(
      const LiveAdaptiveAttempt(
        candidateKey: 'same-quality-audio',
        opened: true,
        openDuration: Duration(seconds: 10),
        firstFrameDuration: Duration(seconds: 10),
      ),
      at: start,
    );
    final candidates = [
      _line('other-quality', qualityId: '1080p'),
      _line('same-quality-audio', video: false),
    ];
    expect(
      selector.choose(candidates, preferredQualityId: '720p', at: start)?.key,
      'same-quality-audio',
    );
    selector.pinLine('other-quality');
    expect(selector.choose(candidates, at: start)?.key, 'other-quality');
    selector.restoreAutomatic();
    expect(selector.pinnedLineKey, isNull);
  });

  test('failure penalty decays during the session', () {
    final selector = LiveAdaptiveSelector<String>(clock: () => start);
    selector.record(
      const LiveAdaptiveAttempt(candidateKey: 'line', opened: false),
      at: start,
    );
    final immediate = selector.rank([_line('line')], at: start).single.score;
    final later = selector
        .rank([_line('line')], at: start.add(const Duration(minutes: 10)))
        .single
        .score;
    expect(later, lessThan(immediate));
  });

  test('quality cap excludes candidates above the manually selected cap', () {
    final selector = LiveAdaptiveSelector<String>(clock: () => start);
    final candidates = [
      _line('1080', qualityId: '1080p', qualityRank: 3),
      _line('720', qualityId: '720p', qualityRank: 2),
      _line('unknown', qualityId: '', qualityRank: null),
    ];
    expect(
      selector
          .rank(candidates, maxQualityRank: 2, at: start)
          .map((item) => item.candidate.key),
      ['720'],
    );
  });
}
