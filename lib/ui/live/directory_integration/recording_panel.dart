import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;

import '../../../app_device.dart';
import '../../../app_language.dart';
import '../../theme/isle_theme.dart';
import '../../theme/operation_skin.dart';
import '../live_library.dart';
import '../live_recorder.dart';
import 'live_directory_host.dart';

void _message(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

Future<void> showLiveRecordingCenter(BuildContext context) async {
  final service = LiveDirectoryHost.maybeOf(context);
  if (service == null || !service.canRecord) {
    _message(context, tr('当前用户没有此操作权限'));
    return;
  }
  await Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => _RecordingPanel(service)));
}

Future<void> offerLiveRecording(
  BuildContext context,
  LiveChannel channel,
) async {
  final service = LiveDirectoryHost.maybeOf(context);
  if (service == null || !service.allowsRecording(channel)) {
    _message(context, tr('当前设备或频道不支持录制'));
    return;
  }
  if (service.busy) return showLiveRecordingCenter(context);
  final duration = await showDialog<Duration>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(tr('录制直播')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(channel.room.name),
          const SizedBox(height: 8),
          Text(tr('请确认有权录制，选择最长录制时间。达到大小或存储上限时会提前停止。')),
          for (final minutes in [15, 30, 60, 120])
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: Text(tr('{0} 分钟', [minutes])),
              onTap: () => Navigator.pop(context, Duration(minutes: minutes)),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ],
    ),
  );
  if (duration == null || !context.mounted || !service.current) return;
  final start = service.startManual(
    channel,
    stopAt: DateTime.now().add(duration),
  );
  _message(context, tr('正在处理录制请求'));
  final result = await start;
  if (result is LiveScheduleLease) {
    unawaited(
      result.finished.catchError((Object _) {
        if (context.mounted && service.current) {
          _message(context, tr('录制请求失败，请检查录制中心'));
        }
      }),
    );
  }
  if (!context.mounted || !service.current) return;
  _message(context, switch (result) {
    LiveScheduleRefusal.busy => tr('录制被占用，未启动'),
    LiveScheduleRefusal.denied => tr('当前用户没有此操作权限'),
    LiveScheduleRefusal.unavailable => tr('录制请求失败，请检查录制中心'),
    LiveScheduleLease() => tr('请在录制中心查看结果'),
  });
}

class _RecordingPanel extends StatefulWidget {
  const _RecordingPanel(this.service);
  final LiveDirectoryService service;

  @override
  State<_RecordingPanel> createState() => _RecordingPanelState();
}

String _state(LiveRecordingState state) => switch (state) {
  LiveRecordingState.queued => tr('正在处理录制请求'),
  LiveRecordingState.recording => tr('录制中'),
  LiveRecordingState.retrying => tr('等待续录'),
  LiveRecordingState.stopping => tr('正在停止录制'),
  LiveRecordingState.completed => tr('已完成'),
  LiveRecordingState.cancelled => tr('已停止'),
  LiveRecordingState.failed => tr('录制失败'),
  LiveRecordingState.blocked => tr('录制权限已失效，已停止录制'),
};

String _time(Duration duration) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(duration.inHours)}:${two(duration.inMinutes % 60)}:'
      '${two(duration.inSeconds % 60)}';
}

String _size(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MiB';

class _RecordingPanelState extends State<_RecordingPanel> {
  LiveDirectoryService get service => widget.service;
  late Future<LiveRecordingStorageAvailability> _storage = service.load();
  bool _pending = false;

  Future<void> _perform(Future<void> Function() action) async {
    if (_pending || !service.canRecord) return;
    setState(() => _pending = true);
    try {
      await action();
    } catch (_) {
      if (mounted && service.canRecord) {
        _message(context, tr('录制操作失败，请检查文件和权限'));
      }
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  Future<void> _delete(LiveRecordingEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(tr('删除录制')),
        content: Text(tr('删除「{0}」的记录和本机片段？已导出的副本会保留。', [entry.title])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await service.delete(entry, confirmed: true);
  }

  Future<void> _export(LiveRecordingEntry entry) async {
    final String? destination;
    if (Platform.isAndroid) {
      if (!await AppDevice.requestVideoExport()) {
        if (mounted) _message(context, tr('没有视频导出权限'));
        return;
      }
      destination = null;
    } else {
      destination = await FilePicker.getDirectoryPath();
      if (destination == null) return;
    }
    if (!mounted || !service.canRecord) return;
    final complete = await service.export(entry, (file, name) async {
      if (destination == null) {
        await AppDevice.exportVideo(file.path, 'Live Recordings', name);
        return 'Movies/Live Recordings/$name';
      }
      final output = File(path.join(destination, path.basename(name)));
      await output.create(exclusive: true);
      try {
        await file.openRead().pipe(output.openWrite());
        return output.path;
      } catch (_) {
        await output.delete().catchError((Object _) => output);
        rethrow;
      }
    });
    if (mounted && service.current) {
      _message(context, complete ? tr('已导出') : tr('部分片段未导出，请检查文件和权限'));
    }
  }

  Future<void> _open(LiveRecordingEntry entry, LiveRecordingSegment segment) =>
      service.openSegment(entry, segment, (file) async {
        if (!mounted || !service.canRecord) return;
        if (service.conflictReason?.call() != null) {
          _message(context, tr('请先关闭小窗或后台播放'));
          return;
        }
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => _RecordingViewer(service, entry, file),
          ),
        );
      });

  Widget _entry(LiveRecordingEntry entry) {
    final theme = Theme.of(context);
    final isle = OperationSkin.isIsle(theme);
    final local = MaterialLocalizations.of(context);
    final start = entry.createdAt.toLocal();
    final progress = service.progress;
    final active = service.active?.id == entry.id;
    final elapsed = progress?.entry.id == entry.id
        ? progress!.recorded
        : entry.duration;
    final exportable = entry.segments.any(
      (segment) => segment.state == LiveRecordingSegmentState.verified,
    );
    return Card(
      color: isle ? theme.colorScheme.surfaceContainer : null,
      shape: isle
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(IsleTheme.groupRadius),
            )
          : null,
      child: ExpansionTile(
        key: PageStorageKey(entry.id),
        initiallyExpanded: active,
        title: Text(entry.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [
            entry.origin == LiveRecordingOrigin.scheduled
                ? tr('预约录制')
                : tr('手动录制'),
            local.formatShortDate(start),
            local.formatTimeOfDay(TimeOfDay.fromDateTime(start)),
            _state(entry.state),
            _time(elapsed),
            if (entry.bytes > 0) _size(entry.bytes),
          ].join(' · '),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        children: [
          if (active && progress != null)
            LinearProgressIndicator(value: service.progressFraction),
          if (entry.failure.isNotEmpty)
            Text(entry.failure, maxLines: 3, overflow: TextOverflow.ellipsis),
          for (final segment in entry.segments)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.movie_outlined),
              title: Text(tr('片段 {0}', [segment.sequence])),
              subtitle: Text(
                [
                  _time(segment.duration),
                  _size(segment.bytes),
                  if (segment.gapBefore > Duration.zero)
                    tr('中断 {0}', [_time(segment.gapBefore)]),
                  if (segment.exportedPath.isNotEmpty) tr('已导出'),
                  if (segment.state == LiveRecordingSegmentState.invalid)
                    tr('本地片段不存在，无法打开'),
                  if (segment.failure.isNotEmpty) tr('导出失败'),
                ].join(' · '),
              ),
              trailing: IconButton(
                tooltip: tr('打开片段'),
                onPressed: _pending || active || !entry.terminal
                    ? null
                    : () => _perform(() => _open(entry, segment)),
                icon: const Icon(Icons.play_circle_outline_rounded),
              ),
            ),
          if (entry.terminal && !active)
            Wrap(
              spacing: 8,
              children: [
                if (exportable)
                  TextButton.icon(
                    onPressed: _pending
                        ? null
                        : () => _perform(() => _export(entry)),
                    icon: const Icon(Icons.ios_share),
                    label: Text(tr('导出')),
                  ),
                TextButton.icon(
                  onPressed: _pending
                      ? null
                      : () => _perform(() => _delete(entry)),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(tr('删除')),
                ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('录制中心'))),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          if (!service.canRecord ||
              LiveDirectoryHost.maybeOf(context) != service) {
            return Center(child: Text(tr('当前用户没有此操作权限')));
          }
          final entries = service.entries;
          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: entries.length + 1,
            itemBuilder: (context, index) {
              if (index != 0) return _entry(entries[index - 1]);
              return Column(
                children: [
                  if (service.busy)
                    FilledButton.icon(
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: Text(tr('停止录制')),
                      onPressed: _pending ? null : () => _perform(service.stop),
                    ),
                  FutureBuilder(
                    future: _storage,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return TextButton(
                          onPressed: () =>
                              setState(() => _storage = service.load()),
                          child: Text(tr('无法读取录制索引，点击重试')),
                        );
                      }
                      if (!snapshot.hasData) {
                        return const LinearProgressIndicator();
                      }
                      final bytes = snapshot.data!.availableBytes;
                      return Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          [
                            bytes == null
                                ? tr('当前平台无法查询可用存储空间')
                                : tr('可用空间 {0}', [_size(bytes)]),
                            if (entries.isEmpty && !service.busy) tr('还没有录制记录'),
                          ].join(' · '),
                        ),
                      );
                    },
                  ),
                ],
              );
            },
          );
        },
      ),
    ),
  );
}

class _RecordingViewer extends StatefulWidget {
  const _RecordingViewer(this.service, this.entry, this.file);
  final LiveDirectoryService service;
  final LiveRecordingEntry entry;
  final String file;

  @override
  State<_RecordingViewer> createState() => _RecordingViewerState();
}

class _RecordingViewerState extends State<_RecordingViewer>
    with WidgetsBindingObserver {
  final _player = Player();
  late final _video = VideoController(_player);
  late final StreamSubscription<String> _errors;
  bool _failed = false;

  bool get _allowed =>
      widget.service.canRecord &&
      widget.service.access.allowsSource(widget.entry.source);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.service.access.store.addListener(_checkAccess);
    _errors = _player.stream.error.listen(_fail);
    if (_allowed) {
      unawaited(
        _player.open(Media(File(widget.file).uri.toString())).catchError(_fail),
      );
    }
  }

  void _checkAccess() {
    if (_allowed) return;
    unawaited(_player.stop());
    if (mounted) setState(() => _failed = true);
  }

  void _fail(Object _) {
    if (mounted) setState(() => _failed = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_player.pause());
  }

  @override
  void dispose() {
    widget.service.access.store.removeListener(_checkAccess);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_errors.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('录制中心'))),
    body: SafeArea(
      child: _failed || !_allowed
          ? Center(child: Text(tr('无法打开录制片段')))
          : Video(controller: _video),
    ),
  );
}
