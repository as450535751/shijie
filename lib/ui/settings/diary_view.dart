import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_build.dart';
import '../../app_language.dart';
import '../../diagnostic_bundle.dart';
import '../../diary_service.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';

final _failure = RegExp('err|fail|exception|异常|失败', caseSensitive: false);

class DiaryView extends StatefulWidget {
  const DiaryView({super.key});

  @override
  State<DiaryView> createState() => _DiaryViewState();
}

class _DiaryViewState extends State<DiaryView> {
  final _scroll = ScrollController();
  var _focused = false;
  var _exporting = false;

  @override
  void initState() {
    super.initState();
    DiaryService.refreshNativeLogs().whenComplete(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -120.0,
      LogicalKeyboardKey.arrowDown => 120.0,
      _ => null,
    };
    if (event is KeyUpEvent || step == null || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final position = _scroll.position;
    if (step < 0 && position.pixels <= 0) return KeyEventResult.ignored;
    _scroll.animateTo(
      (position.pixels + step).clamp(0, position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: DiaryService.fullText));
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('日记已复制'))));
    }
  }

  Future<void> _export() async {
    setState(() => _exporting = true);
    String? result;
    try {
      final scope = AppScope.of(context);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr('导出脱敏诊断包')),
          content: Text(tr('ZIP 包含运行环境和近期事件摘要，不包含原始日志、播放地址或内存转储。')),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(tr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(tr('导出')),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final bytes = await DiagnosticBundle.collect(
        version: scope.version,
        television: scope.television,
      );
      if (!mounted) return;
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final saved = await FilePicker.saveFile(
        fileName: '$appSlug-diagnostics-$date.zip',
        bytes: bytes,
        mimeType: 'application/zip',
      );
      if (saved != null) result = tr('诊断包已保存');
    } on PlatformException catch (error) {
      result = error.code == 'explorer_not_found'
          ? tr('当前设备没有系统文件管理器，无法选择或保存文件')
          : tr('无法保存诊断包');
    } catch (_) {
      result = tr('无法保存诊断包');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
    if (mounted && result != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(result)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Wrap(
            spacing: 8,
            children: [
              FocusRing(
                radius: 999,
                child: TextButton.icon(
                  onPressed: _copy,
                  icon: const Icon(Icons.copy_rounded),
                  label: Text(tr('复制全部')),
                ),
              ),
              FocusRing(
                radius: 999,
                child: TextButton.icon(
                  onPressed: _exporting ? null : _export,
                  icon: const Icon(Icons.download_outlined),
                  label: Text(tr('导出脱敏诊断包')),
                ),
              ),
              FocusRing(
                radius: 999,
                child: TextButton.icon(
                  onPressed: _exporting ? null : DiaryService.clear,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: Text(tr('清空')),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ValueListenableBuilder(
            valueListenable: DiaryService.revision,
            builder: (context, _, _) {
              final entries = DiaryService.entries.reversed.toList();
              if (entries.isEmpty) {
                return StatusView(
                  title: tr('暂无日记记录'),
                  icon: Icons.receipt_long_outlined,
                );
              }
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Focus(
                  onFocusChange: (focused) =>
                      setState(() => _focused = focused),
                  onKeyEvent: (_, event) => _onKey(event),
                  child: Material(
                    color: colors.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: focusVisible(_focused)
                          ? BorderSide(color: colors.onSurface, width: 2)
                          : BorderSide.none,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SelectionArea(
                      child: ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.all(12),
                        itemCount: entries.length,
                        itemBuilder: (context, index) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            entries[index],
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              color: _failure.hasMatch(entries[index])
                                  ? colors.error
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
