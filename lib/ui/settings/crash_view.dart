import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../crash_reporter.dart';
import '../widgets/focus_ring.dart';
import '../widgets/status_view.dart';

class CrashView extends StatefulWidget {
  const CrashView({super.key});

  @override
  State<CrashView> createState() => _CrashViewState();
}

class _CrashViewState extends State<CrashView> {
  String? _disk;
  var _loaded = false;

  @override
  void initState() {
    super.initState();
    CrashReporter.readDisk().then((text) {
      if (mounted) {
        setState(() {
          _disk = text;
          _loaded = true;
        });
      }
    });
  }

  List<String> get _entries {
    final disk = _disk?.trim();
    if (disk == null || disk.isEmpty) {
      return CrashReporter.recent.reversed.toList();
    }
    final merged = {...disk.split('\n'), ...CrashReporter.recent}.toList();
    return merged.reversed.toList();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _entries.join('\n')));
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('诊断记录已复制'))));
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
          child: Row(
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
                  onPressed: () async {
                    await CrashReporter.clear();
                    if (mounted) setState(() => _disk = null);
                  },
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: Text(tr('清空')),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: !_loaded
              ? StatusView(title: tr('读取中'), icon: Icons.hourglass_empty)
              : _entries.isEmpty
              ? StatusView(
                  title: tr('暂无崩溃或退出记录'),
                  icon: Icons.verified_outlined,
                )
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Material(
                    color: colors.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SelectionArea(
                      child: ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: _entries.length,
                        itemBuilder: (context, index) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            _entries[index],
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
