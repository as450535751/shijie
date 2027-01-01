import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../../core_bridge.dart';
import '../../../local_store.dart';
import '../../theme/isle_theme.dart';
import '../../theme/operation_skin.dart';
import '../live_library.dart';
import 'live_schedule.dart';

class LiveScheduleHost extends StatefulWidget {
  const LiveScheduleHost({
    super.key,
    required this.store,
    required this.repository,
    required this.termsVersion,
    required this.child,
    this.recorder,
    this.supportsStatus,
    this.allowsReminder,
  });

  final LocalStore? store;
  final AppRepository repository;
  final int termsVersion;
  final Widget child;
  final LiveScheduleRecorder? recorder;
  final bool Function(LiveChannel channel)? supportsStatus;
  final bool Function(LiveChannel channel)? allowsReminder;

  static LiveSchedule? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Scope>()?.schedule;

  @override
  State<LiveScheduleHost> createState() => _LiveScheduleHostState();
}

class _LiveScheduleHostState extends State<LiveScheduleHost>
    with WidgetsBindingObserver {
  LiveSchedule? _schedule;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.store?.addListener(_changed);
    _bind();
  }

  @override
  void didUpdateWidget(LiveScheduleHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.store != oldWidget.store) {
      oldWidget.store?.removeListener(_changed);
      widget.store?.addListener(_changed);
    }
    if (widget.store != oldWidget.store ||
        widget.repository != oldWidget.repository ||
        widget.termsVersion != oldWidget.termsVersion) {
      _bind();
    } else if (widget.recorder != oldWidget.recorder ||
        widget.allowsReminder != oldWidget.allowsReminder ||
        widget.supportsStatus != oldWidget.supportsStatus) {
      unawaited(_schedule?.refresh());
    }
  }

  bool get _enabled {
    final store = widget.store;
    return store != null &&
        !store.locked &&
        store.acceptedTerms >= widget.termsVersion;
  }

  void _changed() {
    if (_enabled ? _schedule?.current != true : _schedule != null) {
      setState(_bind);
    }
  }

  void _bind() {
    _schedule?.dispose();
    _schedule = null;
    if (!_enabled) return;
    _schedule = LiveSchedule(
      store: widget.store!,
      repository: widget.repository,
      termsVersion: widget.termsVersion,
      recorder: LiveScheduleRecorder(
        allows: (channel) => widget.recorder?.allows(channel) == true,
        start: (request) => widget.recorder!.start(request),
      ),
      supportsStatus: (channel) =>
          widget.supportsStatus?.call(channel) ??
          channel.room.liveStatus != null,
      allowsReminder: (channel) => widget.allowsReminder?.call(channel) ?? true,
    );
    final state = WidgetsBinding.instance.lifecycleState;
    unawaited(_schedule!.setForeground(state == AppLifecycleState.resumed));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(_schedule?.setForeground(state == AppLifecycleState.resumed));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store?.removeListener(_changed);
    _schedule?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Scope(
    schedule: _schedule,
    child: Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_schedule case final schedule?)
          ListenableBuilder(
            listenable: schedule,
            builder: (context, _) {
              final plan = schedule.notice;
              if (plan == null) return const SizedBox.shrink();
              return _Banner(
                key: ObjectKey(plan),
                schedule: schedule,
                plan: plan,
              );
            },
          ),
      ],
    ),
  );
}

class _Scope extends InheritedWidget {
  const _Scope({required this.schedule, required super.child});
  final LiveSchedule? schedule;

  @override
  bool updateShouldNotify(_Scope oldWidget) => schedule != oldWidget.schedule;
}

class _Banner extends StatefulWidget {
  const _Banner({super.key, required this.schedule, required this.plan});
  final LiveSchedule schedule;
  final LivePlan plan;

  @override
  State<_Banner> createState() => _BannerState();
}

class _BannerState extends State<_Banner> {
  late final Timer _timer;

  void _dismiss() => widget.schedule.dismiss(widget.plan);

  @override
  void initState() {
    super.initState();
    final remaining = widget.plan.start?.difference(widget.schedule.now);
    const limit = Duration(seconds: 10);
    _timer = Timer(
      remaining != null && remaining < limit ? remaining : limit,
      _dismiss,
    );
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final channel = widget.schedule.channelOf(plan);
    if (channel == null) return const SizedBox.shrink();
    final programme = widget.schedule.programmeOf(plan);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final local = MaterialLocalizations.of(context);
    final title = programme == null
        ? tr('{0} 开播了', [
            channel.room.nick.isEmpty ? channel.room.name : channel.room.nick,
          ])
        : tr('{0} · {1} 开始播放《{2}》', [
            channel.room.name,
            local.formatTimeOfDay(
              TimeOfDay.fromDateTime(programme.start.toLocal()),
            ),
            programme.title,
          ]);
    return SafeArea(
      minimum: const EdgeInsets.all(12),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Semantics(
            liveRegion: true,
            child: Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(
                OperationSkin.isIsle(theme) ? IsleTheme.groupRadius : 12,
              ),
              color: colors.inverseSurface,
              child: Row(
                children: [
                  const SizedBox(width: 12),
                  Icon(
                    Icons.notifications_active_outlined,
                    size: 20,
                    color: colors.inversePrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onInverseSurface,
                      ),
                    ),
                  ),
                  Semantics(
                    label: local.closeButtonLabel,
                    child: IconButton(
                      onPressed: _dismiss,
                      color: colors.onInverseSurface,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
