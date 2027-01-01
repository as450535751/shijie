import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../module_debug_session.dart';
import '../widgets/form_text_field.dart';
import '../widgets/group_card.dart';

Future<void> copyDebugText(BuildContext context, String text) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  var message = tr('已复制');
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    message = tr('复制失败');
  }
  if (messenger != null && messenger.mounted) {
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

Future<void> showDebugItem(
  BuildContext context,
  String title,
  String message,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    scrollable: true,
    content: SelectableText(
      message,
      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
    ),
    actions: [
      TextButton.icon(
        onPressed: () => copyDebugText(context, message),
        icon: const Icon(Icons.copy_rounded, size: 18),
        label: Text(tr('复制')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(MaterialLocalizations.of(context).closeButtonLabel),
      ),
    ],
  ),
);

Future<void> showModuleInfo(
  BuildContext context,
  ModuleDebugSession session,
) async {
  final module = session.module;
  final erase = await showDialog<bool>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        String names(List values) =>
            values.isEmpty ? tr('无') : values.join('、');
        final info = session.diagnostics;
        return AlertDialog(
          title: Text(tr('模块信息与状态')),
          scrollable: true,
          content: SelectableText(
            [
              '${module.name} · ${module.id} ${module.version}',
              'API ${module.api}',
              '${tr('能力')}：${names(module.capabilities)}',
              '${tr('域名')}：${names(module.hosts)}',
              if (module.baseUrl.isNotEmpty) '${tr('基址')}：${module.baseUrl}',
              '${tr('持久状态')}：${names(info['saved'] as List? ?? const [])}',
              '${tr('内存缓存')}：${names(info['cached'] as List? ?? const [])}',
              if (session.diagnosticError.isNotEmpty) session.diagnosticError,
            ].join('\n\n'),
          ),
          actions: [
            TextButton(
              onPressed: session.busy
                  ? null
                  : () => Navigator.pop(context, true),
              child: Text(
                tr('清空模块状态'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(MaterialLocalizations.of(context).closeButtonLabel),
            ),
          ],
        );
      },
    ),
  );
  if (!context.mounted || erase != true) return;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('清空模块状态')),
      content: Text(tr('将清除「{0}」的持久状态和临时缓存，可能需要重新登录。', [module.name])),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(tr('清空')),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true) return;
  try {
    await session.clearState();
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('模块状态已清空'))));
    }
  } catch (error) {
    if (context.mounted) await showDebugItem(context, tr('清空失败'), '$error');
  }
}

String _clock(DateTime date) =>
    date.toLocal().toIso8601String().substring(11, 19);

class ModuleResultTile extends StatelessWidget {
  const ModuleResultTile({
    super.key,
    required this.result,
    this.showTime = false,
  });
  final ModuleTestResult result;
  final bool showTime;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, color) = switch (result.outcome) {
      ModuleOutcome.failed => (Icons.error_outline_rounded, colors.error),
      ModuleOutcome.warning => (Icons.warning_amber_rounded, colors.tertiary),
      ModuleOutcome.passed => (
        Icons.check_circle_outline_rounded,
        colors.primary,
      ),
    };
    return ListTile(
      dense: true,
      horizontalTitleGap: 10,
      leading: Icon(
        icon,
        color: color,
        size: 20,
        semanticLabel: result.outcome.label,
      ),
      title: Text(
        '${showTime ? '${_clock(result.time)} · ' : ''}${result.step.label}',
      ),
      trailing: Text('${result.elapsedMs} ms'),
      subtitle: Text(
        result.message,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: result.outcome == ModuleOutcome.failed
            ? TextStyle(color: color)
            : null,
      ),
      onTap: () => showDebugItem(context, result.summary, result.message),
    );
  }
}

class ModuleDebugLogs extends StatefulWidget {
  const ModuleDebugLogs({
    super.key,
    required this.session,
    required this.runtime,
  });
  final ModuleDebugSession session;
  final bool runtime;

  @override
  State<ModuleDebugLogs> createState() => _ModuleDebugLogsState();
}

class _ModuleDebugLogsState extends State<ModuleDebugLogs>
    with AutomaticKeepAliveClientMixin {
  final _filter = TextEditingController();
  bool _errors = false;
  bool _recent = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final session = widget.session;
    final runtime = widget.runtime;
    final word = _filter.text.trim().toLowerCase();
    final preview = session.diagnostics['preview'] as String? ?? '';
    final recent = _recent && session.started != null;
    final events = runtime
        ? session.events
              .where(
                (event) =>
                    (!recent || session.inCurrentRun(event)) &&
                    (!_errors || event.failed) &&
                    event.text.toLowerCase().contains(word),
              )
              .toList()
        : const <ModuleEvent>[];
    final history = runtime
        ? const <ModuleTestResult>[]
        : session.history
              .where(
                (result) =>
                    (!_errors || result.outcome == ModuleOutcome.failed) &&
                    '${result.summary} ${result.message}'
                        .toLowerCase()
                        .contains(word),
              )
              .toList();
    final count = runtime ? events.length : history.length;
    return GroupCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 4),
          child: Row(
            spacing: 6,
            children: [
              Expanded(
                child: FormTextField(
                  controller: _filter,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: tr('搜索日志'),
                    prefixIcon: const Icon(Icons.search_rounded),
                    border: const OutlineInputBorder(),
                    suffixIcon: word.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            onPressed: () => setState(_filter.clear),
                          ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              if (runtime)
                IconButton(
                  tooltip: tr('刷新'),
                  onPressed: session.refreshDiagnostics,
                  icon: const Icon(Icons.refresh_rounded),
                )
              else
                IconButton(
                  tooltip: tr('清空执行日志'),
                  onPressed: session.history.isEmpty
                      ? null
                      : session.clearHistory,
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 6,
                    children: [
                      FilterChip(
                        label: Text(tr('仅看失败')),
                        selected: _errors,
                        onSelected: (value) => setState(() => _errors = value),
                      ),
                      if (runtime && session.started != null)
                        FilterChip(
                          label: Text(tr('本次检测')),
                          selected: recent,
                          onSelected: (value) =>
                              setState(() => _recent = value),
                        ),
                    ],
                  ),
                ),
              ),
              Text('$count'),
            ],
          ),
        ),
        const PanelDivider(),
        Expanded(
          child: ListView(
            primary: false,
            children: [
              if (runtime && session.diagnosticError.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.error_outline_rounded),
                  title: Text(session.diagnosticError),
                ),
              if (runtime &&
                  preview.isNotEmpty &&
                  !recent &&
                  preview.toLowerCase().contains(word))
                ListTile(
                  title: Text(tr('最近失败响应摘要')),
                  subtitle: Text(
                    preview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => showDebugItem(context, tr('最近失败响应摘要'), preview),
                ),
              if (count == 0)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    tr(
                      word.isNotEmpty || _errors || recent
                          ? '没有匹配的日志'
                          : '运行检测后在这里查看日志',
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              for (final event in events)
                ListTile(
                  dense: true,
                  leading: Icon(
                    event.failed
                        ? Icons.error_outline_rounded
                        : Icons.receipt_long_outlined,
                    size: 20,
                    color: event.failed
                        ? Theme.of(context).colorScheme.error
                        : null,
                  ),
                  title: Text(
                    [
                      if (event.time case final time?) _clock(time),
                      event.name,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    event.detail,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => showDebugItem(context, event.name, event.text),
                ),
              for (final result in history)
                ModuleResultTile(result: result, showTime: true),
            ],
          ),
        ),
      ],
    );
  }
}
