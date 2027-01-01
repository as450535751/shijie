import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../theme/isle_theme.dart';
import '../../theme/operation_skin.dart';
import '../../widgets/focus_ring.dart';
import '../live_library.dart';
import 'live_schedule.dart';
import 'live_schedule_host.dart';

export 'live_schedule.dart';
export 'live_schedule_host.dart';

String _label(LivePlanKind kind) => switch (kind) {
  LivePlanKind.watch => tr('开播提醒'),
  LivePlanKind.reminder => tr('提前 5 分钟提醒'),
  LivePlanKind.recording => tr('预约录制'),
};

String _issue(LivePlanIssue issue) => switch (issue) {
  LivePlanIssue.cancelled => tr('取消'),
  LivePlanIssue.inactive => tr('请在应用前台解锁当前用户后重试'),
  LivePlanIssue.denied => tr('当前用户没有此操作权限'),
  LivePlanIssue.channelMissing => tr('请先收藏频道，或检查导入的频道是否仍在列表中'),
  LivePlanIssue.statusUnavailable => tr('该频道没有可靠的开播状态'),
  LivePlanIssue.recordingUnavailable => tr('当前设备或频道不支持预约录制'),
  LivePlanIssue.changed => tr('节目单或计划已变更，请重新确认'),
  LivePlanIssue.tooLate => tr('只能预约尚未开始的节目'),
  LivePlanIssue.duplicate => tr('已有相同预约'),
  LivePlanIssue.overlap => tr('录制时间重叠，请先调整已有预约'),
  LivePlanIssue.full => tr('本机计划已满，请先移除旧计划'),
  LivePlanIssue.storage => tr('无法读写本机计划，已暂停执行。请检查存储后重试。'),
};

String _status(LiveSchedule schedule, LivePlan plan) => switch (plan.state) {
  LivePlanState.pending when plan.watch => switch (plan.online) {
    true => tr('已开播'),
    false => tr('未开播'),
    null => tr('状态未知'),
  },
  LivePlanState.pending => tr('等待执行'),
  LivePlanState.review => tr('节目单或计划已变更，请重新确认'),
  LivePlanState.expired => tr('已错过执行时间'),
  LivePlanState.denied => tr('权限或频道不可用，已停用'),
  LivePlanState.issued when !plan.recording => tr('已到提醒时间'),
  LivePlanState.issued when schedule.isRunning(plan) => tr('正在处理录制请求'),
  LivePlanState.issued || LivePlanState.stopped => tr('请在录制中心查看结果'),
  LivePlanState.conflict => tr('录制被占用，未启动'),
  LivePlanState.failed => tr('录制请求失败，请检查录制中心'),
  LivePlanState.stopFailed => tr('无法确认已停止，请检查录制中心'),
};

String _range(BuildContext context, DateTime start, DateTime stop) {
  final local = MaterialLocalizations.of(context);
  final first = start.toLocal();
  final last = stop.toLocal();
  String clock(DateTime time) => local.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  final next = DateUtils.isSameDay(first, last)
      ? ''
      : '${local.formatShortDate(last)} ';
  return '${local.formatShortDate(first)} ${clock(first)} – $next${clock(last)}';
}

String _summary(BuildContext context, LiveSchedule schedule, LivePlan plan) {
  final channel = schedule.channelOf(plan);
  final programme = schedule.programmeOf(plan);
  return [
    if (channel != null) channel.room.name else tr('频道不可用'),
    if (programme != null) programme.title,
    if (!plan.watch) _range(context, plan.start!, plan.stop!),
  ].join(' · ');
}

String get _foreground => tr('仅在本机应用前台提醒和录制。离开前台会停止预约录制，不会在后台唤醒设备。');

Future<T?> _dialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final owner = LiveScheduleHost.maybeOf(context);
  return showDialog<T>(
    context: context,
    builder: (context) {
      if (LiveScheduleHost.maybeOf(context) == owner) return builder(context);
      return AlertDialog(
        content: Text(tr('当前用户已变更，请重试')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      );
    },
  );
}

Future<bool> _prompt(
  BuildContext context,
  String title,
  String body, {
  String? action,
}) async {
  final confirmed = await _dialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(
            action == null
                ? MaterialLocalizations.of(context).closeButtonLabel
                : tr('取消'),
          ),
        ),
        if (action != null)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
      ],
    ),
  );
  return confirmed == true;
}

Future<void> _report(BuildContext context, LivePlanIssue? issue) async {
  if (context.mounted && issue != null && issue != LivePlanIssue.cancelled) {
    await _prompt(context, tr('直播计划'), _issue(issue));
  }
}

Future<void> _reserve(
  BuildContext context,
  LiveSchedule schedule,
  LivePlan plan, {
  LivePlan? replace,
}) async {
  final issue = schedule.check(plan, replace: replace);
  if (issue != null) return _report(context, issue);
  final detail = switch (plan.kind) {
    LivePlanKind.watch => tr('会定期联网查询这位收藏主播。首次查询只记录状态，从未开播变为开播时才提醒。'),
    LivePlanKind.reminder => tr('开始前 5 分钟在应用内提醒。剩余不足 5 分钟时立即提醒，节目开始后不补发。'),
    LivePlanKind.recording => tr(
      '请确认有权录制。按节目起止时间执行，开播后不足 5 分钟返回可录剩余部分。已有录制优先，仍受时长和空间限制。',
    ),
  };
  final body = [
    if (replace != null && !replace.watch)
      tr('替换：{0}', [_summary(context, schedule, replace)]),
    _summary(context, schedule, plan),
    detail,
    _foreground,
  ].join('\n\n');
  if (!await _prompt(context, _label(plan.kind), body, action: tr('确认')) ||
      !context.mounted ||
      !schedule.current) {
    return;
  }
  final result = await schedule.reserve(
    plan,
    confirmed: true,
    replace: replace,
  );
  if (!context.mounted || !schedule.current) return;
  if (result != null) return _report(context, result);
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(tr('已加入本机计划'))));
}

String _removeLabel(LiveSchedule schedule, LivePlan plan) =>
    schedule.isRunning(plan)
    ? tr('停止录制')
    : plan.pending
    ? tr('取消预约')
    : tr('移除计划');

Future<void> _cancel(
  BuildContext context,
  LiveSchedule schedule,
  LivePlan plan,
) async {
  final action = plan.watch ? tr('关闭开播提醒') : _removeLabel(schedule, plan);
  if (!await _prompt(
        context,
        action,
        _summary(context, schedule, plan),
        action: tr('确认'),
      ) ||
      !context.mounted ||
      !schedule.current) {
    return;
  }
  final result = await schedule.cancel(plan);
  if (context.mounted && schedule.current) await _report(context, result);
}

String liveWatchLabel(BuildContext context, LiveChannel channel) =>
    LiveScheduleHost.maybeOf(context)?.watchFor(channel)?.pending == true
    ? tr('关闭开播提醒')
    : tr('开播提醒');

Future<void> showLiveWatch(BuildContext context, LiveChannel channel) async {
  final schedule = LiveScheduleHost.maybeOf(context);
  if (schedule == null) return _report(context, LivePlanIssue.inactive);
  final existing = schedule.watchFor(channel);
  if (existing != null && existing.pending) {
    return _cancel(context, schedule, existing);
  }
  await _reserve(context, schedule, LivePlan.watch(channel), replace: existing);
}

class LiveProgrammeButton extends StatelessWidget {
  const LiveProgrammeButton({
    super.key,
    required this.channel,
    required this.programme,
  });

  final LiveChannel channel;
  final LiveProgramme programme;

  @override
  Widget build(BuildContext context) {
    final schedule = LiveScheduleHost.maybeOf(context);
    if (schedule == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: schedule,
      builder: (context, _) {
        bool selected(LivePlanKind kind) =>
            schedule.planFor(channel, programme, kind)?.pending == true;
        final active =
            selected(LivePlanKind.reminder) || selected(LivePlanKind.recording);
        if (!active && !programme.start.isAfter(schedule.now)) {
          return const SizedBox.shrink();
        }
        return IconButton(
          tooltip: active ? tr('管理预约') : tr('节目预约'),
          isSelected: active,
          icon: const Icon(Icons.event_available_outlined),
          selectedIcon: const Icon(Icons.event_available_rounded),
          onPressed: () => showLiveProgrammePlans(context, channel, programme),
        );
      },
    );
  }
}

Future<void> showLiveProgrammePlans(
  BuildContext context,
  LiveChannel channel,
  LiveProgramme programme,
) async {
  final schedule = LiveScheduleHost.maybeOf(context);
  if (schedule == null) return _report(context, LivePlanIssue.inactive);
  final selected = await _dialog<LivePlanKind>(
    context: context,
    builder: (context) => _Panel(
      title: programme.title,
      child: ListView(
        shrinkWrap: true,
        children: [
          Text(_range(context, programme.start, programme.stop)),
          for (final kind in [LivePlanKind.reminder, LivePlanKind.recording])
            Builder(
              builder: (context) {
                final current = schedule.planFor(channel, programme, kind);
                final issue = schedule.check(
                  LivePlan.programme(channel, programme, kind),
                );
                return _Row(
                  icon: kind == LivePlanKind.reminder
                      ? Icons.notifications_outlined
                      : Icons.fiber_manual_record_outlined,
                  title: _label(kind),
                  subtitle: current != null
                      ? _status(schedule, current)
                      : issue == null
                      ? null
                      : _issue(issue),
                  onTap: current == null && issue != null
                      ? null
                      : () => Navigator.pop(context, kind),
                );
              },
            ),
          Text(_foreground, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    ),
  );
  if (selected == null || !context.mounted || !schedule.current) return;
  final existing = schedule.planFor(channel, programme, selected);
  if (existing != null) return _manage(context, schedule, existing);
  await _reserve(
    context,
    schedule,
    LivePlan.programme(channel, programme, selected),
  );
}

Future<void> showLiveSchedule(BuildContext context) async {
  final schedule = LiveScheduleHost.maybeOf(context);
  if (schedule == null) return _report(context, LivePlanIssue.inactive);
  await _dialog<void>(
    context: context,
    builder: (context) => _Panel(
      title: tr('直播计划'),
      child: ListenableBuilder(
        listenable: schedule,
        builder: (context, _) {
          final plans = schedule.plans;
          if (schedule.storageFailed) {
            return ListView(
              shrinkWrap: true,
              children: [
                Text(_issue(LivePlanIssue.storage)),
                TextButton(
                  onPressed: () => schedule.refresh(retryStorage: true),
                  child: Text(tr('重试')),
                ),
              ],
            );
          }
          return ListView.builder(
            shrinkWrap: true,
            itemCount: plans.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                  child: Text(
                    [
                      _foreground,
                      if (plans.isEmpty)
                        schedule.ready ? tr('还没有直播计划') : tr('正在加载…'),
                    ].join('\n\n'),
                  ),
                );
              }
              final plan = plans[index - 1];
              return _Row(
                icon: plan.recording
                    ? Icons.videocam_outlined
                    : Icons.notifications_outlined,
                title: '${_label(plan.kind)} · ${_status(schedule, plan)}',
                subtitle: _summary(context, schedule, plan),
                onTap: () => _manage(context, schedule, plan),
              );
            },
          );
        },
      ),
    ),
  );
}

Future<void> _manage(
  BuildContext context,
  LiveSchedule schedule,
  LivePlan plan,
) async {
  final channel = schedule.channelOf(plan);
  final candidates = schedule.isRunning(plan) || channel == null
      ? const <LiveProgramme>[]
      : schedule
            .upcoming(plan)
            .where((item) => !plan.pending || !plan.matches(channel, item))
            .toList();
  if (candidates.isEmpty || channel == null) {
    return _cancel(context, schedule, plan);
  }
  final choice = await _dialog<int>(
    context: context,
    builder: (context) => _Panel(
      title: tr('管理预约'),
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: candidates.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return _Row(
              icon: Icons.event_busy_outlined,
              title: _removeLabel(schedule, plan),
              subtitle: _summary(context, schedule, plan),
              onTap: () => Navigator.pop(context, 0),
            );
          }
          final item = candidates[index - 1];
          return _Row(
            icon: Icons.swap_horiz_rounded,
            title: tr('替换为：{0}', [item.title]),
            subtitle: _range(context, item.start, item.stop),
            onTap: () => Navigator.pop(context, index),
          );
        },
      ),
    ),
  );
  if (choice == null || !context.mounted || !schedule.current) return;
  if (choice == 0) return _cancel(context, schedule, plan);
  await _reserve(
    context,
    schedule,
    LivePlan.programme(channel, candidates[choice - 1], plan.kind),
    replace: plan,
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final radius = BorderRadius.circular(isle ? IsleTheme.groupRadius : 18);
    final glass = OperationSkin.isFrosted(theme);
    final body = Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: MaterialLocalizations.of(context).closeButtonLabel,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          Flexible(child: child),
        ],
      ),
    );
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      shape: RoundedRectangleBorder(borderRadius: radius),
      backgroundColor: glass
          ? Colors.transparent
          : theme.colorScheme.surfaceContainer,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500, maxHeight: 520),
        child: glass ? FrostedSurface(borderRadius: radius, child: body) : body,
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final radius = isle ? IsleTheme.thumbnailRadius : 8.0;
    return FocusRing(
      radius: radius,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
        ),
        dense: !isle,
        minTileHeight: isle ? IsleTheme.touchTarget.height : null,
        leading: Icon(icon, size: 20),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle!),
        enabled: onTap != null,
        onTap: onTap,
      ),
    );
  }
}
