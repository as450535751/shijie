import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core_bridge.dart';
import '../../../local_store.dart';
import '../../../models.dart';
import '../live_library.dart';
import 'live_plan.dart';
import 'schedule_catalog.dart';
import 'scheduled_recording.dart';

export 'live_plan.dart'
    show LivePlan, LivePlanIssue, LivePlanKind, LivePlanState;
export 'scheduled_recording.dart' hide LiveScheduleRun;

class LiveSchedule extends ChangeNotifier {
  LiveSchedule({
    required this.store,
    required this.repository,
    required this.termsVersion,
    this.recorder,
    this.supportsStatus,
    this.allowsReminder,
    DateTime Function()? now,
  }) : profileId = store.profile.id,
       profileEpoch = store.profileEpoch,
       _now = now ?? DateTime.now,
       _catalog = LiveScheduleCatalog(store),
       _file = LivePlanFile(store.files.root, store.profile.id) {
    store.addListener(_storeChanged);
  }

  final LocalStore store;
  final AppRepository repository;
  final int termsVersion;
  final String profileId;
  final int profileEpoch;
  final LiveScheduleRecorder? recorder;
  final bool Function(LiveChannel channel)? supportsStatus;
  final bool Function(LiveChannel channel)? allowsReminder;
  final DateTime Function() _now;
  final LiveScheduleCatalog _catalog;
  final LivePlanFile _file;
  final _notices = <LivePlan>[];
  Map<String, LivePlan> _plans = {};
  Future<void> _tail = Future.value();
  LiveScheduleRun? _run;
  Timer? _timer;
  bool _foreground = false;
  bool _disposed = false;
  bool _loaded = false;
  bool _storageFailed = false;
  int _generation = 0;
  DateTime? _nextPoll;
  LivePlan? _polling;

  bool get current =>
      !_disposed &&
      !store.locked &&
      store.profileEpoch == profileEpoch &&
      store.profile.id == profileId &&
      store.acceptedTerms >= termsVersion;
  bool get ready => current && _foreground && _loaded && !_storageFailed;
  bool get storageFailed => _storageFailed;
  DateTime get now => _now().toUtc();
  List<LivePlan> get plans => current
      ? (_plans.values.toList()..sort((a, b) {
          if (a.watch != b.watch) return a.watch ? 1 : -1;
          if (a.watch) return 0;
          return a.start!.compareTo(b.start!);
        }))
      : const [];
  LivePlan? get notice =>
      ready ? _notices.where(_validNotice).firstOrNull : null;
  bool isRunning(LivePlan plan) => current && _run?.plan == plan;

  LivePlan? watchFor(LiveChannel channel) =>
      current ? _plans[LivePlan.watch(channel).id] : null;

  LivePlan? planFor(
    LiveChannel channel,
    LiveProgramme programme,
    LivePlanKind kind,
  ) => current ? _plans[LivePlan.programme(channel, programme, kind).id] : null;

  bool _allowed(LiveChannel channel) =>
      current &&
      (channel.source == importedLiveSource ||
          (store.allowsSource(channel.source) &&
              SourceSite.byId(channel.source).live));

  LiveChannel? channelOf(LivePlan plan) {
    if (!current) return null;
    final channel = _catalog.channel(plan);
    return channel != null && _allowed(channel) ? channel : null;
  }

  LiveProgramme? programmeOf(LivePlan plan) {
    final channel = channelOf(plan);
    return channel == null || plan.watch
        ? null
        : _catalog.programme(channel, plan);
  }

  List<LiveProgramme> upcoming(LivePlan plan) {
    final channel = channelOf(plan);
    final time = now;
    if (channel == null || plan.watch) return const [];
    return _catalog
        .programmes(channel)
        .where((p) => p.start.isAfter(time))
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
  }

  void dismiss(LivePlan plan) {
    if (_notices.remove(plan) && current) notifyListeners();
  }

  Future<void> setForeground(bool foreground) async {
    if (_disposed) return;
    if (_foreground != foreground) {
      _generation++;
      _foreground = foreground;
    }
    if (!foreground) {
      _suspend();
      notifyListeners();
      return;
    }
    await refresh();
  }

  void _suspend() {
    _timer?.cancel();
    _notices.clear();
    _run?.stop();
  }

  void _storeChanged() {
    if (!current) {
      _generation++;
      _suspend();
      notifyListeners();
      return;
    }
    _checkRun();
    _pruneNotices();
    if (_foreground && _plans.isNotEmpty) unawaited(refresh());
  }

  void _pruneNotices() {
    final count = _notices.length;
    _notices.removeWhere((plan) => !_validNotice(plan));
    if (_notices.length != count) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_storeChanged);
    _suspend();
    super.dispose();
  }

  Future<LivePlanIssue?> _queue(Future<LivePlanIssue?> Function() action) {
    final next = _tail.then((_) async {
      if (!current) return LivePlanIssue.inactive;
      try {
        return await action();
      } catch (_) {
        if (current) {
          _storageFailed = true;
          _suspend();
          notifyListeners();
        }
        return LivePlanIssue.storage;
      } finally {
        _arm();
      }
    });
    _tail = next.then<void>((_) {});
    return next;
  }

  Future<bool> _save(
    Map<String, LivePlan> next, {
    bool Function()? guard,
  }) async {
    bool valid() => current && !_storageFailed && (guard?.call() ?? true);
    if (!await _file.write(next.values, valid) || !current) return false;
    _plans = next;
    _notices.removeWhere((plan) => !_validNotice(plan));
    notifyListeners();
    return true;
  }

  Future<void> refresh({bool retryStorage = false}) async {
    await _queue(() async {
      if (!_foreground || (_storageFailed && !retryStorage)) return null;
      if (!_loaded || _storageFailed) {
        final saved = await _file.read();
        if (!current) return null;
        _plans = saved;
        _storageFailed = false;
        _loaded = true;
        notifyListeners();
      }
      await _tick();
      return null;
    });
  }

  LivePlanIssue? _access(LivePlan plan, LiveChannel channel) {
    if (!_allowed(channel)) return LivePlanIssue.denied;
    try {
      if (plan.recording) {
        if (!store.canDownload) return LivePlanIssue.denied;
        if (recorder?.allows(channel) != true) {
          return LivePlanIssue.recordingUnavailable;
        }
        if (channel.source == importedLiveSource &&
            liveHttpUri(channel.url) == null) {
          return LivePlanIssue.recordingUnavailable;
        }
      } else {
        if (allowsReminder?.call(channel) == false) return LivePlanIssue.denied;
        if (plan.watch &&
            (channel.source == importedLiveSource ||
                !(supportsStatus?.call(channel) ??
                    channel.room.liveStatus != null))) {
          return LivePlanIssue.statusUnavailable;
        }
      }
    } catch (_) {
      return LivePlanIssue.denied;
    }
    return null;
  }

  LivePlanIssue? check(LivePlan plan, {LivePlan? replace}) {
    if (_storageFailed) return LivePlanIssue.storage;
    if (!ready) return LivePlanIssue.inactive;
    final channel = _catalog.channel(plan);
    if (channel == null) return LivePlanIssue.channelMissing;
    final issue = _access(plan, channel);
    if (issue != null) return issue;
    if (!plan.watch) {
      if (!plan.start!.isAfter(now)) return LivePlanIssue.tooLate;
      if (_catalog.programme(channel, plan) == null) {
        return LivePlanIssue.changed;
      }
    }
    if (replace != null &&
        (_plans[replace.id] != replace ||
            replace.kind != plan.kind ||
            replace.channelId != plan.channelId ||
            isRunning(replace))) {
      return LivePlanIssue.changed;
    }
    final existing = _plans[plan.id];
    if (existing != null &&
        (existing != replace || existing.state == LivePlanState.issued)) {
      return LivePlanIssue.duplicate;
    }
    if (plan.recording &&
        _plans.values.any(
          (other) =>
              other != replace &&
              (other.pending || isRunning(other)) &&
              plan.overlaps(other),
        )) {
      return LivePlanIssue.overlap;
    }
    if (replace == null && _plans.length >= LivePlan.capacity) {
      return LivePlanIssue.full;
    }
    return null;
  }

  Future<LivePlanIssue?> reserve(
    LivePlan plan, {
    required bool confirmed,
    LivePlan? replace,
  }) => _queue(() async {
    if (!confirmed) return LivePlanIssue.cancelled;
    if (!plan.pending || plan.checkedAt != null) return LivePlanIssue.changed;
    final issue = check(plan, replace: replace);
    if (issue != null) return issue;
    final next = {..._plans};
    if (replace != null) next.remove(replace.id);
    next[plan.id] = plan;
    if (!await _save(
      next,
      guard: () => check(plan, replace: replace) == null,
    )) {
      return LivePlanIssue.changed;
    }
    await _tick();
    return null;
  });

  Future<LivePlanIssue?> cancel(LivePlan plan) => _queue(() async {
    if (!ready) {
      return _storageFailed ? LivePlanIssue.storage : LivePlanIssue.inactive;
    }
    if (_plans[plan.id] != plan) return LivePlanIssue.changed;
    if (isRunning(plan)) {
      _run!.stop();
      return null;
    }
    if (!await _save({..._plans}..remove(plan.id))) {
      return LivePlanIssue.inactive;
    }
    return null;
  });

  LivePlanState? _invalid(LivePlan plan, DateTime time) {
    if (plan.missed(time)) return LivePlanState.expired;
    final channel = _catalog.channel(plan);
    if (channel == null || _access(plan, channel) != null) {
      return LivePlanState.denied;
    }
    if (!plan.watch && _catalog.programme(channel, plan) == null) {
      return LivePlanState.review;
    }
    return null;
  }

  bool _validNotice(LivePlan plan) =>
      ready && _plans[plan.id] == plan && _invalid(plan, now) == null;

  Future<void> _tick() async {
    if (!ready) return;
    _checkRun();
    _pruneNotices();
    final time = now;
    final generation = _generation;
    final next = <String, LivePlan>{};
    final due = <LivePlan>[];
    for (final plan in _plans.values) {
      if (plan.watch && _catalog.channel(plan) == null) continue;
      if (!plan.watch &&
          time.difference(plan.stop!) >= const Duration(days: 1)) {
        continue;
      }
      var item = plan;
      if (plan.pending) {
        final invalid = _invalid(plan, time);
        if (invalid != null) {
          item = plan.withState(invalid);
        } else if (!plan.watch &&
            !time.isBefore(plan.due!) &&
            !(plan.recording && _run?.stopping == true)) {
          item = plan.withState(LivePlanState.issued);
          due.add(item);
        }
      }
      next[plan.id] = item;
    }
    if (!mapEquals(next, _plans)) {
      if (!await _save(next, guard: () => ready && generation == _generation)) {
        return;
      }
    }
    for (final plan in due) {
      if (!ready || generation != _generation) break;
      final invalid = _invalid(plan, now);
      if (invalid != null) {
        await _update(plan, invalid);
      } else if (plan.recording) {
        _startRecording(plan);
      } else {
        _show(plan);
      }
    }
    _poll();
  }

  void _show(LivePlan plan) {
    if (!_validNotice(plan)) return;
    _notices.add(plan);
    notifyListeners();
  }

  Future<void> _update(LivePlan plan, LivePlanState state) async {
    if (current && !_storageFailed && _plans[plan.id] == plan) {
      await _save({..._plans, plan.id: plan.withState(state)});
    }
  }

  bool _runAllowed(LiveScheduleRun run) {
    final plan = run.plan;
    final time = now;
    final channel = channelOf(plan);
    return ready &&
        _run == run &&
        _plans[plan.id] == plan &&
        !time.isBefore(plan.start!) &&
        time.isBefore(plan.stop!) &&
        channel != null &&
        mapEquals(channel.headers, run.channel.headers) &&
        _access(plan, channel) == null &&
        _catalog.programme(channel, plan) != null;
  }

  void _checkRun() {
    final run = _run;
    if (run != null && !_runAllowed(run)) run.stop();
  }

  void _startRecording(LivePlan plan) {
    if (_run != null) {
      unawaited(
        _queue(() async {
          await _update(plan, LivePlanState.conflict);
          return null;
        }),
      );
      return;
    }
    final channel = channelOf(plan)!;
    final programme = _catalog.programme(channel, plan)!;
    late final LiveScheduleRun run;
    run = LiveScheduleRun(plan, channel, (state) {
      if (_run == run) _run = null;
      if (current) {
        unawaited(
          _queue(() async {
            await _update(plan, state);
            await _tick();
            return null;
          }),
        );
      }
    });
    _run = run;
    unawaited(
      run.start(
        recorder: recorder!,
        profileId: profileId,
        profileEpoch: profileEpoch,
        programme: programme,
        repository: repository,
        valid: () => _runAllowed(run),
        now: () => now,
      ),
    );
    if (current) notifyListeners();
  }

  DateTime _pollAt(LivePlan plan, DateTime time) {
    final due = plan.due;
    if (due == null || due.difference(time) > const Duration(minutes: 32)) {
      return time;
    }
    return due;
  }

  bool _throttled(DateTime time) {
    final next = _nextPoll;
    return next != null &&
        next.isAfter(time) &&
        next.difference(time) <= const Duration(seconds: 10);
  }

  void _poll() {
    final time = now;
    if (!ready || _polling != null || _throttled(time)) return;
    LivePlan? next;
    for (final plan in _plans.values) {
      if (!plan.watch || !plan.pending || _pollAt(plan, time).isAfter(time)) {
        continue;
      }
      if (plan.checkedAt == null) {
        next = plan;
        break;
      }
      if (next == null || _pollAt(plan, time).isBefore(_pollAt(next, time))) {
        next = plan;
      }
    }
    if (next == null || _invalid(next, time) != null) return;
    _polling = next;
    _nextPoll = time.add(const Duration(seconds: 10));
    unawaited(_query(next, channelOf(next)!, _generation));
  }

  Future<void> _query(
    LivePlan plan,
    LiveChannel channel,
    int generation,
  ) async {
    bool? result;
    try {
      result = await repository
          .liveStatus(channel.source, channel.room.id)
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
    _polling = null;
    bool valid() =>
        ready &&
        generation == _generation &&
        _plans[plan.id] == plan &&
        _invalid(plan, now) == null;
    await _queue(() async {
      if (!valid()) return null;
      final checked = plan.checked(now, result);
      if (await _save({..._plans, plan.id: checked}, guard: valid) &&
          plan.lastOnline == false &&
          result == true &&
          generation == _generation) {
        _show(checked);
      }
      return null;
    });
  }

  void _arm() {
    _timer?.cancel();
    if (!ready || _plans.isEmpty) return;
    final time = now;
    DateTime? wake;
    final check = time.add(const Duration(seconds: 45));
    for (final plan in _plans.values) {
      DateTime at;
      if (plan.pending) {
        if (plan.watch && _polling != null) continue;
        if (plan.recording && _run?.stopping == true) continue;
        at = plan.watch ? _pollAt(plan, time) : plan.due!;
        if (plan.watch && _throttled(time) && _nextPoll!.isAfter(at)) {
          at = _nextPoll!;
        }
        if (at.isAfter(check)) at = check;
      } else {
        if (plan.watch) continue;
        at = isRunning(plan) ? check : plan.stop!.add(const Duration(days: 1));
      }
      if (wake == null || at.isBefore(wake)) wake = at;
    }
    if (wake != null) {
      _timer = Timer(wake.difference(time), () => unawaited(refresh()));
    }
  }
}
