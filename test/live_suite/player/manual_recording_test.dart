import 'dart:async';

import 'package:duanju_app/ui/live/player_integration/manual_recording.dart';
import 'package:duanju_app/ui/live/schedule/scheduled_recording.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LiveManualRecording manual;
  late List<ManualRecordingEvent> events;
  late bool granted;
  late int stops;
  late Completer<void> done;
  late LiveScheduleLease lease;
  setUp(() {
    granted = true;
    events = [];
    manual = LiveManualRecording(
      allowed: () => granted,
      changed: () {},
      report: events.add,
    );
    done = Completer<void>();
    stops = 0;
    lease = LiveScheduleLease(stop: () async => stops++, finished: done.future);
  });

  test(
    'shared recorder can refuse a manual request while a reservation owns it',
    () async {
      await manual.start((_) async => LiveScheduleRefusal.busy);
      await manual.stop();
      expect(events, [ManualRecordingEvent.busy]);
      expect(manual.busy, isFalse);
      expect(stops, 0);
    },
  );

  test(
    'abort while acquiring stops only the late lease once and keeps drain busy',
    () async {
      final start = Completer<LiveScheduleStart>();
      final pending = manual.start((_) => start.future);
      expect(manual.busy, isTrue);
      expect(manual.recording, isFalse);
      await manual.start((_) => fail('duplicate'));
      await manual.stop();
      await manual.stop();
      start.complete(lease);
      await pending;
      expect(stops, 1);
      expect(manual.stopping, isTrue);
      await manual.stop();
      expect(stops, 1);
      done.complete();
      await done.future;
      expect(manual.busy, isFalse);
      expect(events, [
        ManualRecordingEvent.busy,
        ManualRecordingEvent.finished,
      ]);
    },
  );

  test(
    'exit before start handles late errors with no callback to old player',
    () async {
      final start = Completer<LiveScheduleStart>();
      final pending = manual.start((_) => start.future);
      manual.close();
      start.complete(lease);
      await pending;
      expect(stops, 1);
      done.completeError(StateError('ended'));
      await Future<void>.value();
      expect(events, isEmpty);
      expect(manual.busy, isFalse);
    },
  );

  test('cancellation followed by refusal never stops another owner', () async {
    final pending = Completer<LiveScheduleStart>();
    final starting = manual.start((_) => pending.future);
    await manual.stop();
    expect(manual.stopping, isTrue);
    pending.complete(LiveScheduleRefusal.busy);
    await starting;
    await manual.stop();
    expect(manual.busy, isFalse);
    expect(stops, 0);
    expect(events, isEmpty);
    await manual.start((_) async => lease);
    expect(manual.recording, isTrue);
    expect(stops, 0);
    await manual.stop();
    expect(stops, 1);
    done.complete();
    await done.future;
    expect(manual.busy, isFalse);
  });

  test(
    'profile and download permission are checked on both sides of acquisition',
    () async {
      granted = false;
      await manual.start((_) => fail('no permission'));
      expect(events, [ManualRecordingEvent.denied]);
      granted = true;
      await manual.start((_) async {
        granted = false;
        return lease;
      });
      expect(stops, 1);
      expect(manual.recording, isFalse);
      done.complete();
      await done.future;
    },
  );

  test(
    'failed stop remains owned until completion or another explicit stop',
    () async {
      await manual.start(
        (_) async => LiveScheduleLease(
          stop: () async {
            if (++stops == 1) throw StateError('not stopped');
          },
          finished: done.future,
        ),
      );
      expect(manual.recording, isTrue);
      await manual.stop();
      expect(manual.recording, isTrue);
      expect(events, [ManualRecordingEvent.stopFailed]);
      await manual.stop();
      expect(stops, 2);
      done.complete();
      await done.future;
      expect(manual.busy, isFalse);
    },
  );

  test(
    'completion before disposal cannot stop a later scheduled job',
    () async {
      await manual.start((_) async => lease);
      done.complete();
      await done.future;
      expect(manual.busy, isFalse);
      manual.close();
      expect(stops, 0);
      expect(events.single, ManualRecordingEvent.finished);
    },
  );
}
