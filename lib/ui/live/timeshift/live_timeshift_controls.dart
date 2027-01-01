import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app_language.dart';
import '../../theme/operation_skin.dart';
import 'live_timeshift_controller.dart';
import 'timeshift_window.dart';

String _elapsed(Duration value) {
  String part(int n) => n.toString().padLeft(2, '0');
  return '${part(value.inMinutes)}:${part(value.inSeconds % 60)}';
}

String _notice(TimeshiftNotice value) => switch (value) {
  TimeshiftNotice.expired => tr('回看窗口已变化'),
  TimeshiftNotice.seekFailed => tr('回退失败，请返回实时'),
  TimeshiftNotice.playbackFailed => tr('无法恢复播放，请重新连接'),
  TimeshiftNotice.cacheDenied => tr('当前线路未获准临时缓存'),
  TimeshiftNotice.cacheFailed => tr('临时缓存不可用'),
  TimeshiftNotice.lowMemory => tr('可用内存不足，无法扩展回看窗口'),
  TimeshiftNotice.preferenceFailed => tr('无法保存上次选择'),
};

String _unavailable(TimeshiftMode mode) => switch (mode) {
  TimeshiftMode.recording => tr('录制时无法回看'),
  TimeshiftMode.lowLatency => tr('低延迟模式下无法回看'),
  TimeshiftMode.restricted => tr('当前线路不支持回看'),
  TimeshiftMode.normal => tr('暂无可回看片段'),
};

Size _tapSize(BuildContext context) =>
    OperationSkin.of(Theme.of(context)).television
    ? const Size(52, 48)
    : const Size(44, 44);

class LiveTimeshiftReturnButton extends StatelessWidget {
  const LiveTimeshiftReturnButton({super.key, required this.controller});

  final LiveTimeshiftController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.canReturn) return const SizedBox.shrink();
      final behind = controller.window?.behind;
      return IconButton(
        style: IconButton.styleFrom(minimumSize: _tapSize(context)),
        tooltip: [
          tr('返回实时'),
          if (behind != null) tr('距回看末端 {0}', [_elapsed(behind)]),
        ].join(' · '),
        icon: const Icon(Icons.live_tv_rounded, size: 21),
        onPressed: controller.busy
            ? null
            : () => unawaited(controller.goLive()),
      );
    },
  );
}

class LiveTimeshiftControls extends StatelessWidget {
  const LiveTimeshiftControls({
    super.key,
    required this.controller,
    this.showUnavailable = true,
  });

  final LiveTimeshiftController controller;
  final bool showUnavailable;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.active) return const SizedBox.shrink();
      final window = controller.window;
      final notice = controller.notice;
      final controls = window != null || controller.canReturn;
      final showOptions =
          controller.canRequestBuffer ||
          controller.buffer != TimeshiftBuffer.off;
      if (!controls && !showOptions && notice == null && !showUnavailable) {
        return const SizedBox.shrink();
      }
      final theme = Theme.of(context);
      final caption = theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      );
      final size = _tapSize(context);
      return FocusTraversalGroup(
        policy: WidgetOrderTraversalPolicy(),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (notice != null)
              Semantics(
                liveRegion: true,
                child: Text(_notice(notice), style: caption),
              )
            else if (window == null && showUnavailable)
              Text(_unavailable(controller.mode), style: caption),
            if (controls)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                children: [
                  if (window != null) ...[
                    Text(
                      tr('距回看末端 {0}', [_elapsed(window.behind)]),
                      style: caption,
                    ),
                    for (final step in TimeshiftStep.values)
                      IconButton(
                        icon: Icon(
                          step == TimeshiftStep.ten
                              ? Icons.replay_10_rounded
                              : Icons.replay_30_rounded,
                        ),
                        tooltip: tr('回退 {0} 秒', [step.amount.inSeconds]),
                        style: IconButton.styleFrom(minimumSize: size),
                        onPressed: controller.canRewind(step)
                            ? () => unawaited(controller.rewind(step))
                            : null,
                      ),
                  ],
                  if (controller.canReturn)
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(minimumSize: size),
                      onPressed: controller.busy
                          ? null
                          : () => unawaited(controller.goLive()),
                      child: Text(tr('返回实时')),
                    ),
                ],
              ),
            if (showOptions) ...[
              Text(tr('站源允许后仅本次缓存，时长受内存和码率限制'), style: caption),
              Wrap(
                spacing: 2,
                children: [
                  for (final choice in TimeshiftBuffer.values)
                    _choice(context, choice, size),
                ],
              ),
            ],
          ],
        ),
      );
    },
  );

  Widget _choice(BuildContext context, TimeshiftBuffer choice, Size size) {
    final colors = Theme.of(context).colorScheme;
    final selected = controller.buffer == choice;
    final last =
        choice != TimeshiftBuffer.off &&
        controller.buffer == TimeshiftBuffer.off &&
        choice == controller.lastChoice;
    final label = choice == TimeshiftBuffer.off
        ? tr('关闭')
        : tr('{0} 分钟', [choice.minutes]);
    final enabled =
        !controller.busy &&
        !selected &&
        (choice == TimeshiftBuffer.off || controller.canRequestBuffer);
    return Semantics(
      selected: selected,
      child: TextButton(
        style: TextButton.styleFrom(
          minimumSize: size,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          backgroundColor: selected ? colors.primaryContainer : null,
          disabledForegroundColor: selected ? colors.onPrimaryContainer : null,
        ),
        onPressed: enabled
            ? () => unawaited(controller.chooseBuffer(choice))
            : null,
        child: Text(last ? tr('上次：{0}', [label]) : label),
      ),
    );
  }
}
