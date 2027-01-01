import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../live_library.dart';

enum LivePlanKind { watch, reminder, recording }

enum LivePlanState {
  pending,
  review,
  expired,
  denied,
  issued,
  conflict,
  failed,
  stopped,
  stopFailed,
}

enum LivePlanIssue {
  cancelled,
  inactive,
  denied,
  channelMissing,
  statusUnavailable,
  recordingUnavailable,
  changed,
  tooLate,
  duplicate,
  overlap,
  full,
  storage,
}

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String livePlanChannelId(LiveChannel channel) => _digest(channel.key);

String livePlanGuideId(LiveChannel channel) =>
    channel.guideId.isEmpty ? channel.room.id : channel.guideId;

String _binding(LiveChannel channel) => _digest([
  channel.key,
  livePlanGuideId(channel),
  if (channel.source == importedLiveSource) channel.url,
]);

String _programmeId(LiveProgramme programme) =>
    _digest([programme.source, programme.channel, programme.title]);

class LivePlan {
  const LivePlan._({
    required this.kind,
    required this.channelId,
    required this.binding,
    required this.programmeId,
    required this.start,
    required this.stop,
    this.state = LivePlanState.pending,
    this.lastOnline,
    this.checkedAt,
    this.failures = 0,
  });

  factory LivePlan.watch(LiveChannel channel) => LivePlan._(
    kind: LivePlanKind.watch,
    channelId: livePlanChannelId(channel),
    binding: '',
    programmeId: '',
    start: null,
    stop: null,
  );

  factory LivePlan.programme(
    LiveChannel channel,
    LiveProgramme programme,
    LivePlanKind kind,
  ) {
    if (kind == LivePlanKind.watch) throw ArgumentError.value(kind);
    return LivePlan._(
      kind: kind,
      channelId: livePlanChannelId(channel),
      binding: _binding(channel),
      programmeId: _programmeId(programme),
      start: programme.start.toUtc(),
      stop: programme.stop.toUtc(),
    );
  }

  static const lead = Duration(minutes: 5);
  static const lateStart = Duration(minutes: 5);
  static const capacity = 128;

  final LivePlanKind kind;
  final String channelId;
  final String binding;
  final String programmeId;
  final DateTime? start;
  final DateTime? stop;
  final LivePlanState state;
  final bool? lastOnline;
  final DateTime? checkedAt;
  final int failures;

  bool get watch => kind == LivePlanKind.watch;
  bool get recording => kind == LivePlanKind.recording;
  bool get pending => state == LivePlanState.pending;
  bool? get online => failures == 0 ? lastOnline : null;
  String get id =>
      '$channelId:${kind.name}:${start?.millisecondsSinceEpoch ?? 0}';

  DateTime? get due => switch (kind) {
    LivePlanKind.watch => checkedAt?.add(Duration(minutes: 2 << failures)),
    LivePlanKind.reminder => start!.subtract(lead),
    LivePlanKind.recording => start,
  };

  bool missed(DateTime now) =>
      !watch &&
      (recording
          ? !now.isBefore(stop!) || !now.isBefore(start!.add(lateStart))
          : !now.isBefore(start!));

  bool overlaps(LivePlan plan) =>
      recording &&
      plan.recording &&
      start!.isBefore(plan.stop!) &&
      stop!.isAfter(plan.start!);

  bool matches(LiveChannel channel, LiveProgramme programme) =>
      !watch &&
      start!.isAtSameMomentAs(programme.start) &&
      stop!.isAtSameMomentAs(programme.stop) &&
      livePlanGuideId(channel) == programme.channel &&
      binding == _binding(channel) &&
      programmeId == _programmeId(programme);

  LivePlan withState(LivePlanState value) => LivePlan._(
    kind: kind,
    state: value,
    channelId: channelId,
    binding: binding,
    programmeId: programmeId,
    start: start,
    stop: stop,
    checkedAt: checkedAt,
    lastOnline: lastOnline,
    failures: failures,
  );

  LivePlan checked(DateTime now, bool? result) => LivePlan._(
    kind: kind,
    channelId: channelId,
    binding: binding,
    programmeId: programmeId,
    start: start,
    stop: stop,
    checkedAt: now,
    lastOnline: result ?? lastOnline,
    failures: result == null ? (failures + 1).clamp(1, 4) : 0,
  );

  Map<String, Object> toJson() => {
    'kind': kind.name,
    'state': state.name,
    'channel': channelId,
    if (watch) ...{
      'checked': ?checkedAt?.millisecondsSinceEpoch,
      'online': ?lastOnline,
      'failures': failures,
    } else ...{
      'binding': binding,
      'programme': programmeId,
      'start': start!.millisecondsSinceEpoch,
      'stop': stop!.millisecondsSinceEpoch,
    },
  };

  factory LivePlan.fromJson(Map<String, dynamic> data) {
    final kind = LivePlanKind.values.byName(data['kind'] as String);
    final watch = kind == LivePlanKind.watch;
    String digest(String key) {
      final value = data[key] as String;
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
        throw const FormatException();
      }
      return value;
    }

    DateTime instant(String key) {
      final time = DateTime.fromMillisecondsSinceEpoch(
        data[key] as int,
        isUtc: true,
      );
      if (time.year < 1970 || time.year > 9999) throw const FormatException();
      return time;
    }

    final plan = LivePlan._(
      kind: kind,
      state: LivePlanState.values.byName(data['state'] as String),
      channelId: digest('channel'),
      binding: watch ? '' : digest('binding'),
      programmeId: watch ? '' : digest('programme'),
      start: watch ? null : instant('start'),
      stop: watch ? null : instant('stop'),
      checkedAt: watch && data.containsKey('checked')
          ? instant('checked')
          : null,
      lastOnline: watch ? data['online'] as bool? : null,
      failures: watch ? data['failures'] as int : 0,
    );
    if (plan.failures < 0 ||
        plan.failures > 4 ||
        (watch && !plan.pending && plan.state != LivePlanState.denied) ||
        (!watch && !plan.stop!.isAfter(plan.start!))) {
      throw const FormatException();
    }
    return plan;
  }
}

class LivePlanFile {
  LivePlanFile(Directory root, String profile)
    : _owner = _digest(profile),
      _file = File(
        path.join(root.path, 'users', _safeId(profile), 'live_schedule.json'),
      );

  static String _safeId(String value) {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(value)) {
      throw const FormatException();
    }
    return value;
  }

  final String _owner;
  final File _file;
  String? _previous;

  Future<String?> _contents() async {
    if (!await _file.exists()) return null;
    if (await _file.length() > 128 * 1024) throw const FormatException();
    return _file.readAsString();
  }

  Future<Map<String, LivePlan>> read() async {
    final text = _previous = await _contents();
    if (text == null) return {};
    final data = jsonDecode(text) as Map<String, dynamic>;
    final rows = data['plans'] as List;
    if (data['version'] != 1 ||
        data['owner'] != _owner ||
        rows.length > LivePlan.capacity) {
      throw const FormatException();
    }
    final plans = <String, LivePlan>{};
    for (final row in rows) {
      final plan = LivePlan.fromJson(row as Map<String, dynamic>);
      if (plans.containsKey(plan.id)) throw const FormatException();
      plans[plan.id] = plan;
    }
    return plans;
  }

  Future<bool> write(Iterable<LivePlan> plans, bool Function() valid) async {
    if (!valid()) return false;
    final text = jsonEncode({
      'version': 1,
      'owner': _owner,
      'plans': plans.toList(),
    });
    if (text == _previous) return true;
    final temp = File(
      '${_file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temp.parent.create(recursive: true);
    try {
      await temp.writeAsString(text, flush: true);
      if (await _contents() != _previous) throw const FormatException();
      if (!valid()) return false;
      temp.renameSync(_file.path);
      _previous = text;
      return true;
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }
}
